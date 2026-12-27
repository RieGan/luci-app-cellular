// eSIM profiles: runs lpac and answers its chip and web requests.
// Everything here blocks, so the daemon only calls it from uloop.task() workers.
'use strict';

import { popen, access, unlink, readfile, writefile } from 'fs';
import { run, limited, command_line } from 'cellular.run';
import * as qmi from 'cellular.qmi';
import * as mm from 'cellular.mm';
import * as parse from 'cellular.parse';
import { guarded } from 'cellular.rollback';

const LPAC = '/usr/lib/lpac';
const AID = 'A0000005591010FFFFFFFF8900000100';
const DIR = '/var/run/cellular';

export function installed() {
	return access(LPAC, 'x') === true;
};

// A session moves the modem to the eSIM slot when needed, and back at the end.
function session(m, report, seconds) {
	let dev = qmi.device(m.ports), home, here, channel, online = true, self;
	for (let s in qmi.slots(dev))
		if (s.active)
			home = here = s.slot;

	let move = function(slot) {
		if (here == slot)
			return null;
		// ModemManager notices a switch it made itself sooner, but has no modem to
		// switch while it still detects the previous card
		let err = mm.switch_slot(m.id, slot) ? qmi.switch_slot(dev, slot) : null;
		if (!err) {
			here = slot;
			channel = null;
			online = false;
		}
		return err;
	};

	self = {
		home,

		to_chip: function() {
			if (channel)
				return null;
			let err = move(m.esim_slot);
			for (let end = time() + 40; !err && !channel && time() < end; ) {
				channel = qmi.open_channel(dev, AID);
				if (!channel)
					sleep(1000);
			}
			return err ?? (channel ? null : 'the eSIM chip does not answer');
		},

		release: function() {
			if (channel)
				qmi.close_channel(dev, channel);
			channel = null;
		},

		// Back to the slot in use before, with mobile data
		to_home: function() {
			if (here == home && online)
				return null;
			self.release();
			let err = move(home);
			if (err) {
				sleep(5000);
				err = move(home);
			}
			if (err)
				return `cannot switch back to SIM slot ${home}: ${err}`;
			if (m.network && !mm.wait_connected(m.id, m.network.name, seconds))
				return `back on SIM slot ${home}, but there is no connection after ${seconds} s`;
			online = true;
			return null;
		},

		// Leave the eSIM slot for good, or restart its card after a profile change:
		// only a card that appears again makes ModemManager read it
		go: function(slot, restart) {
			self.release();
			if (restart && here == slot) {
				let other = filter(map(qmi.slots(dev), (x) => x.slot), (n) => n != slot)[0];
				let err = other ? move(other) : qmi.restart_card(dev);
				if (err)
					return err;
				sleep(2000);
			}
			return move(slot);
		},

		apdu: function(cmd) {
			// the channel may have another number after a slot switch
			let cla = (hex(substr(cmd, 0, 2)) & 0xfc) | channel;
			return qmi.apdu(dev, channel, sprintf('%02X', cla) + substr(cmd, 2));
		},

		// Other uplinks keep working during a session, the modem only on its own slot
		need_home: function() {
			if (here == home)
				return false;
			let r = run([ 'ip', 'route', 'get', '1.1.1.1' ]);
			let d = r.code ? null : match(r.out, / dev ([^ ]+)/);
			return !d || d[1] == m.network?.device || !match(r.out, / src /);
		}
	};
	return self;
}

// lpac checks the operator's signatures itself. The servers use certificates of the
// GSMA, which are not in the system's CA list.
function fetch(req) {
	let body = `${DIR}/esim.tx`, reply = `${DIR}/esim.rx`;
	if (!parse.match_whole(req.url ?? '', /^https:\/\/[A-Za-z0-9.-]+(:[0-9]+)?\/gsma\/rsp2\/[A-Za-z0-9\/]+$/))
		return null;
	unlink(reply);
	writefile(body, hexdec(req.tx ?? ''));

	let args = [ 'uclient-fetch', '--no-check-certificate', '-T', '60', '-O', reply, '--post-file=' + body ];
	for (let h in req.headers ?? []) {
		let ua = match(h, /^User-Agent: *(.*)$/i);
		push(args, ...(ua ? [ '-U', ua[1] ] : [ '--header=' + h ]));
	}
	let r = run([ ...args, req.url ]), code = match(r.out, /HTTP error ([0-9]+)/);
	let data = readfile(reply) ?? '';
	unlink(body);
	unlink(reply);
	if (r.code && !code)
		return null;
	return { rcode: code ? int(code[1]) : 200, rx: hexenc(data) };
}

const STEPS = {
	es9p_initiate_authentication: 'Contacting the operator',
	es9p_authenticate_client: 'Checking the activation code',
	es9p_get_bound_profile_package: 'Downloading the profile',
	es10b_load_bound_profile_package: 'Installing the profile',
	es9p_handle_notification: 'Informing the operator'
};

// lpac 2.3.0 cannot take chip commands over stdio (fixed upstream, not released), but it
// can use an AT port. So it gets a pseudo terminal as AT port, stdin and stdout, and the
// loop below plays the modem and the web client. Returns { data } or { error }.
function lpac(s, report, ...args) {
	let io = require('io');
	let tty = io.open('/dev/ptmx', io.O_RDWR | io.O_NOCTTY | io.O_CLOEXEC);
	if (!tty?.unlockpt())
		return { error: 'cannot open a pseudo terminal' };
	// with all attributes: tcsetattr() loses the control characters it is not given
	tty.tcsetattr({ ...tty.tcgetattr(), iflag: 0, oflag: 0, lflag: 0 });

	let pts = tty.ptsname(), result = { error: 'lpac ended without a result' }, trouble, buf = '';
	// lpac waits forever when its AT port goes away, hence the time limit
	let proc = popen(command_line(limited([ 'sh', '-c', 'P=$1; shift; exec "$@" <$P >$P 2>/dev/null', 'sh', pts,
		'env', 'LPAC_APDU=at', 'LPAC_HTTP=stdio', 'LPAC_APDU_AT_DEVICE=' + pts, 'LPAC_CUSTOM_ISD_R_AID=' + AID, LPAC, ...args ], 1200)), 'r');
	let send = function(data) {
		for (let n = 0; length(data); data = substr(data, n))
			if (!(n = tty.write(data)))
				return;
	};
	let need_chip = function() {
		let err = s.to_chip();
		trouble = err ?? trouble;
		return !err;
	};

	let handle = function(line) {
		let m, data;
		if (match(line, /^AT\+CCHO="/))
			return send(need_chip() ? '+CCHO: 1\r\nOK\r\n' : 'ERROR\r\n');
		if ((m = match(line, /^AT\+CGLA=[0-9]+,[0-9]+,"([0-9A-F]+)"/))) {
			data = need_chip() ? s.apdu(m[1]) : null;
			return send(data ? `+CGLA: ${length(data)},"${data}"\r\nOK\r\n` : 'ERROR\r\n');
		}
		if (match(line, /^AT/))
			return send('OK\r\n');

		let msg = parse.decode(line), p = msg?.payload;
		if (msg?.type == 'progress' && STEPS[p.message])
			report(STEPS[p.message]);
		else if (msg?.type == 'lpa')
			result = p.code == 0 ? { data: p.data } : { error: parse.lpac_error(p) };
		else if (msg?.type == 'http') {
			let err = s.need_home() ? s.to_home() : null;
			data = err ? null : fetch(p);
			if (!data)
				trouble = err ?? 'the server of the operator cannot be reached';
			send(sprintf('%J\n', { type: 'http', payload: data ?? { rcode: 503, rx: '' } }));
		}
	};

	// the read fails when lpac has exited and closed its end
	for (let chunk = tty.read(65536); length(chunk); chunk = tty.read(65536)) {
		let lines = split(buf + chunk, '\n');
		buf = pop(lines);
		for (let line in lines)
			handle(rtrim(line, '\r'));
	}
	proc.close();
	tty.close();
	return result.error && trouble ? { error: trouble } : result;
}

function read_chip(s, report) {
	report('Reading the eSIM');
	let info = lpac(s, report, 'chip', 'info');
	if (info.error)
		return info;
	let l = lpac(s, report, 'profile', 'list');
	if (l.error)
		return l;
	let n = lpac(s, report, 'notification', 'list');
	return {
		eid: info.data?.eidValue,
		free: info.data?.EUICCInfo2?.extCardResource?.freeNonVolatileMemory,
		profiles: map(l.data ?? [], parse.esim_profile),
		pending: map(n.data ?? [], (x) => ({ seq: x.seqNumber, iccid: x.iccid, op: x.profileManagementOperation })),
		read_at: time()
	};
}

// Tell the operator what happened to a profile (all profiles without iccid)
function notify(s, report, iccid) {
	let err, l = lpac(s, report, 'notification', 'list');
	for (let n in l.data ?? []) {
		if (iccid && n.iccid != iccid)
			continue;
		err = lpac(s, report, 'notification', 'process', '-r', `${n.seqNumber}`).error ?? err;
	}
	return l.error ?? err;
}

// Runs fn(s) and returns to the first slot whatever happens
function with_chip(m, report, seconds, fn) {
	let s = session(m, report, seconds), r;
	if (!s.home)
		return { error: 'cannot read the SIM slots of the modem' };
	try {
		r = fn(s);
		if (!r.error) {
			let chip = read_chip(s, report);
			r = chip.error ? chip : { ...r, chip };
		}
	}
	catch (e) {
		r = { error: `internal error: ${e.message}` };
	}
	s.release();
	report('Reconnecting');
	let back = s.to_home();
	if (back)
		r = { ...r, error: r.error ? `${r.error}; ${back}` : back };
	return r;
}

export function read(m, report, seconds) {
	return with_chip(m, report, seconds, () => ({}));
};

export function add(m, a, report, seconds) {
	return with_chip(m, report, seconds, (s) => {
		let args = [ 'profile', 'download', '-s', a.code.server ];
		if (a.code.id)
			push(args, '-m', a.code.id);
		if (match(m.imei ?? '', /^[0-9]{15}$/))
			push(args, '-i', m.imei);
		if (a.confirmation)
			push(args, '-c', a.confirmation);
		let r = lpac(s, report, ...args);
		if (r.error)
			return r;
		return { warning: notify(s, report) };
	});
};

export function rename(m, a, report, seconds) {
	return with_chip(m, report, seconds, (s) => {
		let r = lpac(s, report, 'profile', 'nickname', a.iccid, a.name);
		return r.error ? r : {};
	});
};

export function remove(m, a, report, seconds) {
	return with_chip(m, report, seconds, (s) => {
		let r = lpac(s, report, 'profile', 'delete', a.iccid);
		return r.error ? r : { warning: notify(s, report, a.iccid) };
	});
};

export function disable(m, a, report, seconds) {
	return with_chip(m, report, seconds, (s) => {
		let r = lpac(s, report, 'profile', 'disable', a.iccid);
		return r.error ? r : {};
	});
};

export function send_pending(m, report, seconds) {
	return with_chip(m, report, seconds, (s) => ({ warning: notify(s, report) }));
};

// Change the SIM in use: a profile of the eSIM (iccid) or the card in another slot.
// The APN belongs to the operator, so it changes together with the SIM.
export function use(m, a, report, seconds) {
	let name = m.network.name, old = mm.uci_values(name, [ 'apn' ]);
	let s = session(m, report, seconds), before, changed = false;
	if (!s.home)
		return { error: 'cannot read the SIM slots of the modem' };

	let enable = function(iccid) {
		let r = lpac(s, report, 'profile', 'enable', iccid);
		if (!r.error)
			changed = true;
		return r.error;
	};

	let r = guarded({
		apply: function() {
			let err;
			if (a.iccid) {
				report('Turning on the profile');
				let l = lpac(s, report, 'profile', 'list');
				if (l.error)
					return l.error;
				before = filter(map(l.data, parse.esim_profile), (p) => p.enabled)[0]?.iccid;
				err = before == a.iccid ? null : enable(a.iccid);
			}
			report('Connecting');
			return err ?? s.go(a.slot, changed) ?? mm.uci_apply(name, { apn: a.apn });
		},
		restore: function() {
			report('No connection, going back');
			let err;
			if (changed)
				err = before ? enable(before) : lpac(s, report, 'profile', 'disable', a.iccid).error;
			return s.go(s.home, changed) ?? mm.uci_apply(name, old) ?? err;
		},
		wait: (n) => mm.wait_connected(m.id, name, n)
	}, seconds);

	if (r.error || !a.iccid)
		return r;
	return with_chip(m, report, seconds, (s) => ({ warning: notify(s, report) }));
};

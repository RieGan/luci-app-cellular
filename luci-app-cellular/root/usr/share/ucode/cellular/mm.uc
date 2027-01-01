// ModemManager, netifd and UCI access. Everything here blocks, so the daemon
// only calls it from uloop.task() workers.
'use strict';

import { readfile, writefile, unlink, glob } from 'fs';
import { cursor } from 'uci';
import * as parse from 'cellular.parse';
import * as at from 'cellular.at';
import { guarded, is_connected } from 'cellular.rollback';
import * as ackqueue from 'cellular.ackqueue';
import * as qmi from 'cellular.qmi';
import * as validate from 'cellular.validate';
import { run } from 'cellular.run';

const PIDFILE = '/var/run/modemmanager/modemmanager.pid';
const RUNDIR = '/var/run/cellular';
// seconds: how long a list of modems is used, how often an unfinished SMS that no longer
// changes is read, and how often the temperature is read
const LIST_AGE = 30, SMS_AGE = 300, TEMP_AGE = 30;

function mmcli(...args) {
	return run([ 'mmcli', ...args ]);
}

function query(...args) {
	let r = run([ 'mmcli', '-J', ...args ]);
	return r.code ? null : parse.decode(r.out);
}

function failed(r) {
	return r.code ? parse.error_text(r.out) : null;
}

function uci_open() {
	// own delta directory: never commit changes someone else left uncommitted
	let c = cursor('/etc/config', RUNDIR + '/uci');
	c.load('network');
	return c;
}

function find_iface(device) {
	let r = null;
	uci_open().foreach('network', 'interface', (s) => {
		if (!r && s.proto == 'modemmanager' && s.device == device)
			r = s;
	});
	return r;
}

function iface_status(name) {
	let r = run([ 'ubus', 'call', 'network.interface.' + name, 'status' ]);
	try {
		return r.code ? null : json(r.out);
	}
	catch (e) {
		return null;
	}
}

function first(v) {
	return type(v) == 'array' ? v[0] : v;
}

function network_info(device) {
	let s = find_iface(device);
	if (!s)
		return null;

	let st = iface_status(s['.name']), dev = st?.l3_device;
	let stat = (n) => dev ? parse.num(trim(readfile(`/sys/class/net/${dev}/statistics/${n}`) ?? '')) : null;

	return {
		name: s['.name'],
		apn: s.apn ?? '',
		iptype: s.iptype ?? 'ipv4v6',
		auth: first(s.allowedauth) ?? 'none',
		username: s.username ?? '',
		has_password: !!s.password,
		plmn: s.plmn ?? '',
		allowedmode: s.allowedmode ?? '',
		preferredmode: s.preferredmode ?? '',
		allow_roaming: s.allow_roaming !== '0',
		up: st?.up === true,
		pending: st?.pending === true,
		uptime: st?.uptime,
		device: dev,
		ipv4: map(st?.['ipv4-address'] ?? [], (a) => a.address),
		ipv6: map([ ...(st?.['ipv6-address'] ?? []), ...(st?.['ipv6-prefix-assignment'] ?? []) ], (a) => a.address),
		errors: map(st?.errors ?? [], (e) => e.code),
		rx_bytes: stat('rx_bytes'),
		tx_bytes: stat('tx_bytes')
	};
}

function has_audio(physdev) {
	for (let f in glob(physdev + '/*/bInterfaceClass'))
		if (trim(readfile(f) ?? '') == '01')
			return true;
	return false;
}

function read_caps(m) {
	let ok = (arg) => mmcli('-m', m.path, arg).code == 0;
	return {
		sms: ok('--messaging-status'),
		voice: ok('--voice-status'),
		ussd: ok('--3gpp-ussd-status'),
		audio: has_audio(m.physdev)
	};
}

function locked(m) {
	return m.state in [ 'failed', 'locked', 'initializing', 'unknown' ];
}

function read_sms(m, cache) {
	let known = cache.sms ?? {}, next = {}, l = [], now = time();
	for (let p in parse.paths(query('-m', m.path, '--messaging-list-sms'), 'modem.messaging.sms')) {
		let e = known[p] ?? { first: now };
		// a message still arriving or being sent will change, unless a part got lost
		if (!(e.sms?.state in [ 'received', 'sent', 'stored' ]) && (now - e.first < SMS_AGE || now - e.checked >= SMS_AGE)) {
			e.sms = parse.sms(query('-s', p));
			e.checked = now;
		}
		next[p] = e;
		if (e.sms)
			push(l, e.sms);
	}
	cache.sms = next;
	return l;
}

// Only the Calls page shows calls, and it polls live
function read_calls(m, cache, live) {
	if (live || length(filter(cache.calls ?? [], (c) => c.state != 'terminated')))
		cache.calls = filter(map(parse.paths(query('-m', m.path, '--voice-list-calls'), 'modem.voice.call'),
			(p) => parse.call(query('-o', p))), (c) => !!c);
	return cache.calls ?? [];
}

function read_cells(path) {
	return filter(map(query('-m', path, '--get-cell-info')?.modem?.generic?.['cell-info'] ?? [], parse.cell), (c) => !!c);
}

function read_modem(path, cache, cfg, live, mm_pid) {
	let m = parse.modem(query('-m', path));
	if (!m)
		return null;

	if (!cache.caps || cache.locked != locked(m)) {
		cache.caps = read_caps(m);
		cache.locked = locked(m);
	}
	m.caps = { ...cache.caps };

	if (!locked(m)) {
		if (!cache.signal_setup)
			cache.signal_setup = mmcli('-m', path, `--signal-setup=${cfg.interval}`).code == 0;
		m.signal = parse.signal(query('-m', path, '--signal-get'));
		if (m.caps.sms)
			m.sms = read_sms(m, cache);
		if (m.caps.voice && cfg.calls)
			m.calls = read_calls(m, cache, live);
	}

	// ModemManager shows an eSIM slot as empty until the slot is in use
	let dev = qmi.device(m.ports);
	cache.qmi_slots ??= dev ? qmi.slots(dev) : [];
	for (let s in cache.qmi_slots) {
		if (!s.esim)
			continue;
		m.esim_slot = s.slot;
		for (let x in m.sim_slots)
			if (x.slot == s.slot)
				x.esim = true;
	}

	if (m.sim_path) {
		if (cache.sim_path != m.sim_path || !cache.sim) {
			cache.sim = parse.sim(query('-i', m.sim_path));
			cache.sim_path = m.sim_path;
		}
		m.sim = cache.sim;
	}

	let bearers = {};
	for (let b in m.bearers) {
		let info = cache.bearers?.[b];
		if (live || !info?.connected)
			info = parse.bearer(query('-b', b));
		bearers[b] = info;
		if (info?.connected || !m.bearer)
			m.bearer = info;
	}
	cache.bearers = bearers;
	delete m.bearers;

	m.network = network_info(m.device);
	if (cfg.ack_queue && m.network?.up && m.network.device)
		ackqueue.update(m.network.device, cache);

	m.at_supported = at.supported(m.physdev);
	if (cfg.at_bind && m.at_supported) {
		at.bind(m.physdev, mm_pid);
		m.at_port = at.port(m.physdev);
	}
	m.caps.at = !!m.at_port;

	if (live && !locked(m)) {
		cache.cells = read_cells(path);
		let debug = null;
		if (m.at_port && !cfg.at_busy) {
			if (time() - (cache.temperature_time ?? 0) >= TEMP_AGE) {
				let t = parse.temps(at.command(m.at_port, 'AT^TEMP?', 5).out);
				cache.temperature = length(t) ? { max: max(...map(t, (x) => x.value)), list: t } : null;
				cache.temperature_time = time();
			}

			debug = at.command(m.at_port, 'AT^DEBUG?', 5).out;
			cache.widths = parse.widths(debug);
			let a = parse.antennas(debug);
			if (a)
				cache.antenna_log = [ ...slice(cache.antenna_log ?? [], -5), { time: time(), ...a } ];
		}
		// ModemManager lists only the LTE cells of an NSA connection
		if (m.at_port && '5gnr' in m.access_tech && !length(filter(cache.cells, (c) => c.type == '5gnr'))) {
			if (debug != null)
				cache.nsa_cell = parse.nsa_cell(debug);
			if (cache.nsa_cell)
				push(cache.cells, cache.nsa_cell);
		}
		else {
			cache.nsa_cell = null;
		}
	}
	m.cells = cache.cells ?? [];
	m.widths = cache.widths;
	m.temperature = cache.temperature;
	cache.antenna_log = filter(cache.antenna_log ?? [], (e) => time() - e.time <= 40);
	let antennas = parse.antenna_summary(cache.antenna_log);
	if (antennas)
		m.antennas = antennas;

	return m;
}

// caches: per-modem data kept between polls, keyed by MM process and object path,
// because MM reuses the same paths after a restart. The key "list" holds the paths.
export function snapshot(caches, cfg, live) {
	let pid = trim(readfile(PIDFILE) ?? ''), list = caches?.list;
	if (list?.pid != pid || !length(list.paths) || time() - list.time >= LIST_AGE)
		list = null;

	for (;;) {
		let fresh = !list;
		if (fresh) {
			let doc = query('-L');
			if (!doc)
				return { modems: [], error: 'ModemManager not running', caches: {} };
			list = { pid, paths: parse.paths(doc, 'modem-list'), time: time() };
		}

		let modems = [], next = { list };
		for (let path in list.paths) {
			let key = `${pid}:${path}`, c = caches?.[key] ?? {};
			let m = read_modem(path, c, cfg, live, pid);
			if (m) {
				m.key = key;
				push(modems, m);
				next[key] = c;
			}
		}
		if (fresh || length(modems) == length(list.paths))
			return { modems, caches: next };
		// a modem has gone, e.g. after a reset: look for it under a new path
		list = null;
	}
};

// The object path changes after a reset, the device identifier does not. It does change
// with the IMEI: then look for the same `device`, the place on the USB bus.
function find(value, key) {
	for (let path in parse.paths(query('-L'), 'modem-list')) {
		let m = parse.modem(query('-m', path));
		if (m && m[key ?? 'id'] == value)
			return m;
	}
	return null;
}

// Restarts the modem and waits until back() is true. Returns an error or null.
function restart(path, back) {
	let err = failed(mmcli('-m', path, '--timeout=60', '--reset'));
	if (err)
		return err;

	sleep(10000);
	for (let end = time() + 150; !back(); sleep(2000))
		if (time() > end)
			return 'the modem did not come back after the reset';
	return null;
}

function ifup(name) {
	return failed(run([ 'ifup', name ]));
}

// Sets the bands without a way back. Returns an error or null.
export function put_bands(m, bands) {
	let cur = find(m.id);
	if (!cur)
		return 'modem not found';
	return failed(mmcli('-m', cur.path, '--set-current-bands=' + join('|', bands))) ?? ifup(m.network.name);
};

// The connection right now: device and address can change with every reconnect
export function link(m) {
	let cur = find(m.id);
	return cur ? {
		network: network_info(m.device),
		signal: parse.signal(query('-m', cur.path, '--signal-get')),
		cell: filter(read_cells(cur.path), (c) => c.serving)[0]
	} : null;
};

// search: give up after this many seconds when the modem has not found a network by then
export function wait_connected(id, name, seconds, search) {
	let start = time(), end = start + seconds, retry = start + 20, good = 0;

	while (time() < end) {
		sleep(1000);
		let st = iface_status(name), up = st?.up === true;
		let reg = up || search ? find(id)?.registration : null;
		if (search) {
			// at first it can be left over from before the change
			if (reg in [ 'home', 'roaming' ] && time() - start > 3)
				search = null;
			else if (time() - start >= search)
				return false;
		}
		if (up && is_connected(reg, st)) {
			// once could be a leftover from before the change took effect
			if (++good >= 3)
				return true;
			continue;
		}
		good = 0;
		// netifd gives up after one failed attempt, e.g. while the modem still searches
		if (time() >= retry && st && !st.up && !st.pending) {
			ifup(name);
			retry = time() + 20;
		}
	}
	return false;
};

export function uci_values(name, keys) {
	let c = uci_open(), v = {};
	for (let k in keys)
		v[k] = c.get('network', name, k);
	return v;
};

export function uci_apply(name, values) {
	let c = uci_open();
	for (let k, v in values) {
		if (v == null || v === '')
			c.delete('network', name, k);
		else
			c.set('network', name, k, v);
	}
	return c.commit('network') === true ? ifup(name) : 'cannot write /etc/config/network';
};

function change_uci(m, values, seconds) {
	let name = m.network.name, old = uci_values(name, keys(values));
	return guarded({
		apply: () => uci_apply(name, values),
		restore: () => uci_apply(name, old),
		wait: (s) => wait_connected(m.id, name, s)
	}, seconds);
}

export function switch_slot(id, slot) {
	let m = find(id);
	return m ? failed(mmcli('-m', m.path, '--timeout=60', `--set-primary-sim-slot=${slot}`)) : 'modem not found';
};

export function set_mode(m, mode, seconds) {
	return change_uci(m, { allowedmode: mode.allowed, preferredmode: mode.preferred }, seconds);
};

export function set_operator(m, plmn, seconds) {
	return change_uci(m, { plmn }, seconds);
};

export function set_apn(m, a, seconds) {
	let v = {
		apn: a.apn,
		iptype: a.iptype,
		allowedauth: [ a.auth ],
		username: a.username ?? '',
		allow_roaming: a.allow_roaming === false ? '0' : null
	};
	if (a.password != null)
		v.password = a.password;
	return change_uci(m, v, seconds);
};

export function set_bands(m, bands, seconds) {
	return guarded({
		apply: () => put_bands(m, bands),
		restore: () => put_bands(m, m.current_bands),
		wait: (s) => wait_connected(m.id, m.network.name, s)
	}, seconds);
};

export function scan(m) {
	let r = run([ 'mmcli', '-J', '--timeout=300', '-m', m.path, '--3gpp-scan' ]);
	return r.code ? { error: parse.error_text(r.out) } : { networks: parse.scan(parse.decode(r.out)) };
};

export function power(m, op, seconds) {
	let name = m.network?.name, err;

	if (op == 'low') {
		if (name)
			run([ 'ifdown', name ]);
		// MM only changes the power state of a disabled modem
		err = failed(mmcli('-m', m.path, '--timeout=60', '--disable')) ??
			failed(mmcli('-m', m.path, '--timeout=60', '--set-power-state-low'));
		return err ? { error: err } : {};
	}

	if (op == 'on') {
		err = failed(mmcli('-m', m.path, '--timeout=60', '--set-power-state-on'));
		if (!err)
			err = name ? ifup(name) : failed(mmcli('-m', m.path, '--timeout=60', '--enable'));
		return err ? { error: err } : {};
	}

	err = restart(m.path, () => find(m.id));
	if (err)
		return { error: err };

	if (name && !wait_connected(m.id, name, seconds))
		return { error: `the modem is back, but there is no connection after ${seconds} s` };
	return {};
};

function write_imei(m, imei) {
	let cur = find(m.device, 'device'), port = at.port(m.physdev);
	if (!cur)
		return 'modem not found';
	if (!port)
		return 'the AT port is not available';

	// the modem only accepts a new value after the old one is cleared
	for (let cmd in [ 'AT^NV=550,"0"', `AT^NV=550,9,"${parse.imei_nv(imei)}"` ]) {
		let code = at.command(port, cmd, 30).code;
		// 1 is a clear refusal; without any reply the command may still have worked
		if (code != 1)
			m.imei_touched = true;
		if (code)
			return 'the modem refused to store the IMEI';
	}

	// ModemManager reads the IMEI once per modem object, so a new object has the new one
	let path = cur.path;
	return restart(path, () => {
		cur = find(m.device, 'device');
		return cur?.imei && (cur.imei == imei || cur.path != path);
	}) ?? (cur.imei == imei ? null : `the modem reports the IMEI ${cur.imei} after the restart`);
}

export function set_imei(m, imei, seconds) {
	// offline before the change: a missing connection says nothing about the new IMEI
	let name = m.network?.up ? m.network.name : null;
	let r = guarded({
		apply: () => write_imei(m, imei),
		restore: () => !m.imei_touched ? null :
			(validate.imei(m.imei) ? 'the previous IMEI was not valid' : write_imei(m, m.imei)),
		wait: function(s) {
			let cur = find(m.device, 'device');
			return !!cur && (!name || wait_connected(cur.id, name, s));
		}
	}, seconds);
	return r.error ? r : { imei, modem: find(m.device, 'device')?.id };
};

export function sim(m, a) {
	let r, pin = a.pin;

	switch (a.op) {
	case 'slot':
		r = switch_slot(m.id, a.slot);
		return r ? { error: r } : {};
	case 'pin':
		r = mmcli('-i', m.sim_path, `--pin=${pin}`);
		break;
	case 'puk':
		r = mmcli('-i', m.sim_path, `--puk=${a.puk}`, `--pin=${pin}`);
		break;
	case 'enable_pin':
		r = mmcli('-i', m.sim_path, '--enable-pin', `--pin=${pin}`);
		break;
	case 'disable_pin':
		r = mmcli('-i', m.sim_path, '--disable-pin', `--pin=${pin}`);
		break;
	case 'change_pin':
		r = mmcli('-i', m.sim_path, `--change-pin=${a.new_pin}`, `--pin=${pin}`);
		pin = a.new_pin;
		break;
	}
	if (r.code)
		return { error: parse.error_text(r.out) };

	// netifd unlocks the SIM with this PIN on every ifup
	if (m.network && a.op != 'disable_pin') {
		let c = uci_open();
		c.set('network', m.network.name, 'pincode', pin);
		c.commit('network');
		if (a.op in [ 'pin', 'puk' ])
			ifup(m.network.name);
		else
			run([ 'ubus', 'call', 'network', 'reload' ]);
	}
	return {};
};

export function sms_send(m, number, text) {
	let file = `${RUNDIR}/sms.${time()}`, r;

	// RUNDIR is 0700, so the text is never readable by others
	if (writefile(file, text) == null)
		return { error: 'cannot write temporary file' };
	r = mmcli('-m', m.path, `--messaging-create-sms=number="${number}"`, `--messaging-create-sms-with-text=${file}`);
	unlink(file);

	let path = r.code ? null : parse.created(r.out, 'SMS');
	if (!path)
		return { error: parse.error_text(r.out) };

	r = mmcli('-s', path, '--timeout=120', '--send');
	if (r.code) {
		mmcli('-m', m.path, `--messaging-delete-sms=${path}`);
		return { error: parse.error_text(r.out) };
	}
	return parse.sms(query('-s', path)) ?? {};
};

export function sms_delete(m, ids) {
	let deleted = 0, err;
	for (let p in parse.paths(query('-m', m.path, '--messaging-list-sms'), 'modem.messaging.sms')) {
		if (!(parse.path_id(p) in ids))
			continue;
		let e = failed(mmcli('-m', m.path, `--messaging-delete-sms=${p}`));
		if (e)
			err = e;
		else
			deleted++;
	}
	return err ? { error: err } : { deleted };
};

export function ussd(m, op, text) {
	let r;
	if (op == 'cancel')
		r = mmcli('-m', m.path, '--3gpp-ussd-cancel');
	else
		r = mmcli('-m', m.path, '--timeout=90', (op == 'start' ? '--3gpp-ussd-initiate=' : '--3gpp-ussd-respond=') + text);
	if (r.code)
		return { error: parse.error_text(r.out) };

	let st = query('-m', m.path, '--3gpp-ussd-status')?.modem?.['3gpp']?.ussd;
	return { reply: parse.ussd_reply(r.out), status: st?.status };
};

export function call(m, a) {
	let path, r;

	if (a.op == 'dial') {
		r = mmcli('-m', m.path, `--voice-create-call=number="${a.number}"`);
		path = r.code ? null : parse.created(r.out, 'Call');
		if (!path)
			return { error: parse.error_text(r.out) };
		r = mmcli('-o', path, '--timeout=60', '--start');
	}
	else {
		for (let p in parse.paths(query('-m', m.path, '--voice-list-calls'), 'modem.voice.call'))
			if (parse.path_id(p) == a.id)
				path = p;
		if (!path)
			return { error: 'no such call' };
		r = mmcli('-o', path, '--timeout=60',
			a.op == 'answer' ? '--accept' : (a.op == 'hangup' ? '--hangup' : `--send-dtmf=${a.tones}`));
	}

	let info = parse.call(query('-o', path));
	if (r.code)
		return { error: parse.error_text(r.out) + (info?.reason ? ` (${info.reason})` : '') };
	return info ?? {};
};

export function at_command(m, cmd) {
	let r = at.command(m.at_port, cmd, 30);
	r.out = replace(r.out, /\r/g, '');
	return r.code == 137 ? { error: 'no reply after 30 s' } :
		(r.code && !length(trim(r.out)) ? { error: 'the AT port did not reply' } : { reply: trim(r.out) });
};

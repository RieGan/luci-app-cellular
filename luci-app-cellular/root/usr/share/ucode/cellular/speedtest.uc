// Speed and ping test against Ookla servers, always over the modem. Blocks for about
// 30 s, so the daemon only calls run_test() and quick() from a worker.
'use strict';

import { readfile } from 'fs';
import { cursor } from 'uci';
import * as parse from 'cellular.parse';
import * as store from 'cellular.store';
import { run, limited } from 'cellular.run';

// not in the image that scripts/check.sh compiles with, so not an import
const socket = require('socket');

const LIST = 'https://www.speedtest.net/api/js/servers?engine=js&limit=5';
const KEEP = 50;
const CONNECTIONS = 4, SIZE = 1000000000;
const PHASE = 10000, WARMUP = 2000, PING_PAUSE = 200;
const DRAIN = 1500;
// Download on one band is steady, upload is not: one download, several uploads.
// After a reconnect the network can take 20 s to move a download from LTE to 5G, so that
// one goes on until enough data has arrived, and its best seconds in a row count.
const QUICK_DOWN = 30000, QUICK_BYTES = 200000000, QUICK_STEADY = 3, QUICK_UP = 8000, QUICK_UPS = 3;

function now() {
	let c = clock(true);
	return c[0] * 1000 + c[1] / 1000000;
}

function mean(l) {
	let sum = 0;
	for (let x in l)
		sum += x;
	return length(l) ? int(sum / length(l)) : null;
}

export function history() {
	let l = store.load('speedtests');
	return type(l) == 'array' ? filter(l, (x) => type(x) == 'object') : [];
};

function remember(result) {
	let l = [ ...history(), result ];
	return store.save('speedtests', slice(l, max(0, length(l) - KEEP)));
}

function server_list(own) {
	if (length(own))
		return parse.server(own) ? [ own ] : [];
	return parse.servers(run(limited([ 'uclient-fetch', '-q', '-T', '8', '-O', '-', LIST ], 20)).out);
}

// net: { device, mark, family }. Binding makes the test measure the modem even when
// another link is the default route; the mark keeps mwan3 from rerouting it.
function open(server, net) {
	let part = split(server, ':');
	let to = socket.addrinfo(part[0], null, { family: net.family, socktype: socket.SOCK_STREAM })?.[0]?.addr?.address;
	let s = to ? socket.create(net.family, socket.SOCK_STREAM, 0) : null;
	if (!s)
		return null;

	let limit = { sec: 4, usec: 0 };
	if (s.setopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, net.device) &&
	    s.setopt(socket.SOL_SOCKET, socket.SO_RCVTIMEO, limit) &&
	    s.setopt(socket.SOL_SOCKET, socket.SO_SNDTIMEO, limit) &&
	    (!net.mark || s.setopt(socket.SOL_SOCKET, socket.SO_MARK, net.mark)) &&
	    s.connect(to, int(part[1])) && s.send('HI\n') && substr(s.recv(512) ?? '', 0, 5) == 'HELLO')
		return s;
	s.close();
	return null;
}

function ping(s) {
	let t = now();
	return s.send('PING 1\n') && length(s.recv(512)) ? now() - t : null;
}

function nearest(servers, net) {
	let best = null, best_ms;
	for (let host in servers) {
		let s = open(host, net);
		if (!s)
			continue;
		let l = filter([ ping(s), ping(s), ping(s) ], (x) => x != null);
		s.close();
		if (length(l) && (!best || min(...l) < best_ms)) {
			best = host;
			best_ms = min(...l);
		}
	}
	return best;
}

function idle(server, net) {
	let s = open(server, net), l = [];
	for (let i = 0; s && i < 10; i++) {
		let ms = ping(s);
		if (ms == null)
			break;
		push(l, ms);
		sleep(100);
	}
	s?.close();
	return mean(l);
}

// Moves data over several connections for `phase` ms and measures ping on one more.
// With `enough` it ends after that many bytes, and mbps is the best steady speed.
// Returns { mbps, ms, max_ms }, or null when the server hung up.
function load(server, net, upload, counter, phase, enough) {
	let data = [], buf = 'x', want = upload ? socket.POLLOUT : socket.POLLIN;
	let probe = open(server, net);
	for (let i = 0; i < CONNECTIONS; i++) {
		let s = open(server, net);
		if (s)
			push(data, s);
	}
	while (upload && length(buf) < 65536)
		buf += buf;

	let start = now(), end = start + phase, t = start;
	let from = null, from_time, sent = null, next = start, pings = [];
	let first = counter(), step = first, step_time = start, steps = [];
	for (let s in data)
		s.send(upload ? `UPLOAD ${SIZE} 0\n` : `DOWNLOAD ${SIZE}\n`);

	for (; t < end && length(data); t = now()) {
		if (from == null && t - start >= WARMUP) {
			from = counter();
			from_time = t;
		}
		if (enough && t - step_time >= 1000) {
			let n = counter();
			push(steps, (n - step) * 8.0 / (t - step_time) / 1000);
			step = n;
			step_time = t;
			if (n - first >= enough && from != null && length(steps) >= QUICK_STEADY)
				break;
		}
		if (probe && sent == null && t >= next) {
			probe.send('PING 1\n', socket.MSG_DONTWAIT);
			sent = t;
		}

		let ready = socket.poll(50, ...(probe ? [ [ probe, socket.POLLIN ] ] : []), ...map(data, (s) => [ s, want ]));
		for (let r in ready ?? []) {
			let s = r[0], flags = r[1], n;
			if (!flags)
				continue;
			if (s == probe) {
				if (length(s.recv(512, socket.MSG_DONTWAIT))) {
					t = now();
					if (from != null)
						push(pings, t - sent);
					next = t + PING_PAUSE;
				}
				else {
					s.close();
					probe = null;
				}
				sent = null;
				continue;
			}
			n = upload ? s.send(buf, socket.MSG_DONTWAIT) : length(s.recv(131072, socket.MSG_DONTWAIT));
			// readable without data, or an error, means that the connection has ended
			if (!n && (!upload || flags & (socket.POLLERR | socket.POLLHUP))) {
				s.close();
				data = filter(data, (x) => x != s);
			}
		}
	}

	let bytes = from == null ? 0 : counter() - from;
	// a reply that is still missing is the worst ping of all, so it must count
	if (sent != null && from != null)
		push(pings, t - sent);
	let alive = length(data) > 0;
	for (let s in data)
		s.close();
	probe?.close();

	return alive && from != null ? {
		mbps: int((enough ? parse.best_mean(steps, QUICK_STEADY) : bytes * 8.0 / (t - from_time) / 1000) * 10 + 0.5) / 10.0,
		ms: mean(pings),
		max_ms: length(pings) ? max(...pings) : null
	} : null;
}

// How to reach the modem, and its traffic counters
function target(network) {
	let dev = network.device, mark = cursor().get('mwan3', 'globals', 'mmx_mask');
	let stat = (n) => +trim(readfile(`/sys/class/net/${dev}/statistics/${n}`) ?? '0');
	return {
		net: { device: dev, mark: mark ? +mark : 0, family: length(network.ipv4) ? socket.AF_INET : socket.AF_INET6 },
		rx: () => stat('rx_bytes'),
		tx: () => stat('tx_bytes')
	};
}

// The server for quick(), or null
export function pick_server(network, own) {
	return nearest(server_list(own), target(network).net);
};

// Short test for comparing bands; not stored in the history
export function quick(network, server) {
	let t = target(network), before = t.rx() + t.tx();
	let used = () => t.rx() + t.tx() - before;

	let phases = [ load(server, t.net, false, t.rx, QUICK_DOWN, QUICK_BYTES) ];
	sleep(DRAIN);
	for (let i = 0; i < QUICK_UPS && phases[-1]; i++)
		push(phases, load(server, t.net, true, t.tx, QUICK_UP));
	if (!phases[-1])
		return { error: 'the test server closed the connection', bytes: used() };

	let ping = filter(map(phases, (p) => p.ms), (ms) => ms != null);
	if (!length(ping))
		return { error: 'no ping reply', bytes: used() };
	return { down: phases[0].mbps, up: map(slice(phases, 1), (p) => p.mbps), ping, bytes: used() };
};

export function run_test(m, own, progress) {
	let t = target(m.network), net = t.net, rx = t.rx, tx = t.tx;
	let before = rx() + tx();

	progress('Measuring ping');
	let server = nearest(server_list(own), net);
	if (!server)
		return { error: 'no test server answered over the modem' };
	let idle_ms = idle(server, net);

	progress('Testing download');
	let down = load(server, net, false, rx, PHASE);
	if (!down)
		return { error: 'the test server closed the connection' };
	// let the rest of the download drain, or it would slow down the upload
	sleep(DRAIN);

	progress('Testing upload');
	let up = load(server, net, true, tx, PHASE);
	if (!up)
		return { error: 'the test server closed the connection' };

	let result = {
		time: time(), server, idle_ms,
		down_mbps: down.mbps, down_ms: down.ms, down_max_ms: down.max_ms,
		up_mbps: up.mbps, up_ms: up.ms, up_max_ms: up.max_ms,
		bytes: rx() + tx() - before,
		tech: m.access_tech, nr_snr: m.signal?.['5g']?.snr, lte_snr: m.signal?.lte?.snr
	};
	return remember(result) ? result : { ...result, saved: false };
};

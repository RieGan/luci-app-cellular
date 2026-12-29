// Optional queue for TCP acknowledgements (ACKs). A fast download makes the router send
// thousands of them per second, and the modem then loses other small packets. CAKE sends
// ACKs at a limited rate and drops only those that a newer one replaces. Everything else
// goes through the default queue without a limit.
'use strict';

import { readfile } from 'fs';
import { syslog, LOG_NOTICE, LOG_WARNING } from 'log';
import { run } from 'cellular.run';

const HANDLE = 'ce11:', TABLE = 'inet cellular_ack', KBIT = 400;
const DEFAULTS = [ 'noqueue', 'fq_codel', 'pfifo_fast', 'mq' ];

// No connection opens or closes with such a packet, and it carries no data
const ACK = 'meta l4proto tcp meta length < 81 tcp flags & (syn|fin|rst|psh|ack) == ack';

function first_error(commands) {
	for (let argv in commands) {
		let r = run(argv);
		if (r.code)
			return split(trim(r.out), '\n')[0];
	}
	return null;
}

function setup(dev) {
	let kind = match(run([ 'tc', 'qdisc', 'show', 'dev', dev, 'root' ]).out, /^qdisc ([a-z_]+)/)?.[1];
	if (kind && !(kind in DEFAULTS))
		return `another traffic shaper (${kind}) is active`;

	let qdisc = [ 'tc', 'qdisc', 'add', 'dev', dev ], cls = [ 'tc', 'class', 'add', 'dev', dev, 'parent', HANDLE, 'classid' ];
	return first_error([
		[ ...qdisc, 'root', 'handle', HANDLE, 'htb', 'default', '2' ],
		[ ...cls, HANDLE + '1', 'htb', 'rate', '1gbit', 'quantum', '1514' ],
		[ ...cls, HANDLE + '2', 'htb', 'rate', '1gbit', 'quantum', '1514' ],
		[ ...qdisc, 'parent', HANDLE + '1', 'cake', 'bandwidth', KBIT + 'kbit', 'besteffort', 'nat', 'ack-filter', 'overhead', '0', 'mpu', '0' ],
		[ ...qdisc, 'parent', HANDLE + '2', 'fq_codel' ],
		// adding is harmless when another modem has already done it
		[ 'nft', `add table ${TABLE}; add set ${TABLE} modems { type ifname; }; ` +
			`add chain ${TABLE} post { type filter hook postrouting priority 300; }; ` +
			`flush chain ${TABLE} post; add element ${TABLE} modems { "${dev}" }; ` +
			`add rule ${TABLE} post oifname @modems ${ACK} meta priority set ${HANDLE}1` ]
	]);
}

// Removes the queues from all devices
export function clear() {
	for (let line in split(run([ 'tc', 'qdisc', 'show' ]).out, '\n')) {
		let m = match(line, /^qdisc htb ce11: dev ([^ ]+) root/);
		if (m)
			run([ 'tc', 'qdisc', 'del', 'dev', m[1], 'root' ]);
	}
	run([ 'nft', 'delete', 'table', ...split(TABLE, ' ') ]);
};

// Called on every poll. A new device has lost its queue, also when the name is the same.
export function update(dev, cache) {
	let id = `${dev} ${trim(readfile(`/sys/class/net/${dev}/ifindex`) ?? '')}`;
	if (cache.ack_queue == id)
		return;
	let err = setup(dev);
	if (!err) {
		cache.ack_queue = id;
		cache.ack_error = null;
		syslog(LOG_NOTICE, 'ACK queue is on for %s', dev);
		return;
	}
	run([ 'tc', 'qdisc', 'del', 'dev', dev, 'root', 'handle', HANDLE ]);
	if (cache.ack_error != err)
		syslog(LOG_WARNING, 'cannot set up the ACK queue for %s: %s', dev, err);
	cache.ack_error = err;
};

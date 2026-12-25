// SIM slots and smart card commands through qmicli. Always with -p: ModemManager uses
// the same proxy, and a second program reading the port itself would steal its replies.
'use strict';

import { run, limited } from 'cellular.run';
import * as parse from 'cellular.parse';

function qmicli(dev, arg) {
	return run(limited([ 'qmicli', '-p', '-d', dev, arg ], 20));
}

// "cdc-wdm0 (qmi)" in the port list of ModemManager
export function device(ports) {
	for (let p in ports ?? []) {
		let m = match(p, /^(cdc-wdm[0-9]+) \(qmi\)$/);
		if (m)
			return '/dev/' + m[1];
	}
	return null;
};

export function slots(dev) {
	let r = qmicli(dev, '--uim-get-slot-status');
	return r.code ? [] : parse.qmi_slots(r.out);
};

export function switch_slot(dev, n) {
	let r = qmicli(dev, `--uim-switch-slot=${n}`);
	return r.code ? parse.error_text(r.out) : null;
};

export function restart_card(dev) {
	let r = qmicli(dev, '--uim-sim-power-off=1');
	sleep(1000);
	r = qmicli(dev, '--uim-sim-power-on=1');
	return r.code ? parse.error_text(r.out) : null;
};

// The active card is always logical slot 1. Returns the channel number or null.
export function open_channel(dev, aid) {
	let r = qmicli(dev, '--uim-open-logical-channel=1,' + aid);
	let m = r.code ? null : match(r.out, /completed: ([0-9]+)/);
	return m ? int(m[1]) : null;
};

export function close_channel(dev, channel) {
	qmicli(dev, `--uim-close-logical-channel=1,${channel}`);
};

// Hex in, hex out; null when the modem refuses
export function apdu(dev, channel, hex) {
	let r = qmicli(dev, `--uim-send-apdu=1,${channel},${hex}`);
	let m = r.code ? null : match(r.out, /completed: ([0-9A-Fa-f:]+)/);
	return m ? replace(m[1], /:/g, '') : null;
};

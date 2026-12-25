// AT port of the Foxconn T99W175 / Dell DW5930e in its 05c6:9025 USB layout:
// interface 2 is the AT port, interface 4 is QMI and carries the data connection.
'use strict';

import { readfile, writefile, readlink, glob, basename, access, stat } from 'fs';
import { syslog, LOG_WARNING, LOG_NOTICE } from 'log';
import { run, limited } from 'cellular.run';

const NEW_ID = '/sys/bus/usb-serial/drivers/option1/new_id';
const ID = '05c6 9025';
const RULE = '/lib/udev/rules.d/78-mm-cellular-at.rules';
const LOCK = '/var/run/cellular/at.lock';

function driver(usb, n) {
	let l = readlink(`${usb}:1.${n}/driver`);
	return l ? basename(l) : null;
}

export function supported(physdev) {
	return !!physdev && trim(readfile(physdev + '/idVendor') ?? '') == '05c6' &&
		trim(readfile(physdev + '/idProduct') ?? '') == '9025';
};

export function port(physdev) {
	let usb = physdev + '/' + basename(physdev);
	let l = glob(usb + ':1.2/ttyUSB*');
	return length(l) ? '/dev/' + basename(l[0]) : null;
};

// ModemManager reads its udev rules only when it starts. Without ours it would probe
// the diagnostic ports, which hangs the modem until the kernel resets the USB device.
function rule_active(mm_pid) {
	let start = split(trim(readfile(`/proc/${mm_pid}/stat`) ?? ''), ' ')[21];
	let boot = match(readfile('/proc/stat') ?? '', /btime ([0-9]+)/);
	let rule = stat(RULE);
	// the start time is in 1/100 s after boot
	return !!start && !!boot && !!rule && int(boot[1]) + int(start) / 100 > rule.ctime;
}

export function bind(physdev, mm_pid) {
	let name = basename(physdev), usb = physdev + '/' + name;
	let qmi = driver(usb, 4);

	// the option driver may grab the data interface after a replug: give it back first
	if (qmi == 'option') {
		syslog(LOG_WARNING, 'option driver took the QMI interface of %s, returning it to qmi_wwan', name);
		writefile('/sys/bus/usb/drivers/option/unbind', name + ':1.4');
		writefile('/sys/bus/usb/drivers/qmi_wwan/bind', name + ':1.4');
		return;
	}
	if (qmi != 'qmi_wwan' || driver(usb, 2))
		return;

	if (!mm_pid || !access(RULE))
		return;
	if (!rule_active(mm_pid)) {
		syslog(LOG_NOTICE, 'restarting ModemManager once so that it leaves the AT port alone');
		// not "restart": the new process would find the bus name taken and give up for a minute
		run([ '/etc/init.d/modemmanager', 'stop' ]);
		for (let i = 0; i < 40 && access(`/proc/${mm_pid}`); i++)
			sleep(500);
		run([ '/etc/init.d/modemmanager', 'start' ]);
		return;
	}

	if (!access(NEW_ID))
		run([ 'modprobe', 'option' ]);
	if (index(readfile(NEW_ID) ?? '', ID) >= 0)
		writefile('/sys/bus/usb/drivers/option/bind', name + ':1.2');
	else
		writefile(NEW_ID, ID + ' ff');

	if (driver(usb, 4) == 'option') {
		writefile('/sys/bus/usb/drivers/option/unbind', name + ':1.4');
		writefile('/sys/bus/usb/drivers/qmi_wwan/bind', name + ':1.4');
	}
	if (port(physdev))
		syslog(LOG_NOTICE, 'AT port of %s is %s', name, port(physdev));
};

export function command(tty, cmd, seconds) {
	return run([ 'flock', LOCK, ...limited([ 'sms_tool', '-d', tty, 'at', cmd ], seconds) ]);
};

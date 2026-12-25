// Apply a change, and put the old settings back when the connection does not return.
'use strict';

// spec: { apply(): error|null, restore(): error|null, wait(seconds): bool }
export function guarded(spec, seconds) {
	let err = spec.apply();

	if (!err && spec.wait(seconds))
		return { connected: true };

	let why = err ?? `no connection after ${seconds} s`;
	let rerr = spec.restore();

	if (rerr)
		return { error: `${why}; restoring the previous settings failed: ${rerr}` };
	if (!spec.wait(seconds))
		return { error: `${why}; previous settings restored, but the connection has not come back` };
	return { error: `${why}; previous settings restored` };
};

// One look at the modem and the interface
export function is_connected(registration, iface) {
	return registration in [ 'home', 'roaming' ] && iface?.up === true;
};

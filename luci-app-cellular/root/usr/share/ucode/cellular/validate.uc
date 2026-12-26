// Input validation. Every function returns an error string, or null when the value is fine.
'use strict';

function str(v) {
	return type(v) == 'string' ? v : null;
}

function re(v, r) {
	return str(v) != null && index(v, '\n') < 0 && index(v, '\0') < 0 && !!match(v, r);
}

export function number(v) {
	return re(v, /^\+?[0-9]{3,15}$/) ? null : 'invalid phone number';
};

export function text(v) {
	let n = 0;
	// count characters, not bytes: skip UTF-8 continuation bytes
	for (let i = 0; i < length(str(v) ?? ''); i++)
		if ((ord(v, i) & 0xc0) != 0x80)
			n++;
	return (n >= 1 && n <= 1000 && index(v, '\0') < 0) ? null : 'text must have 1 to 1000 characters';
};

export function apn(v) {
	return re(v, /^[A-Za-z0-9._-]{0,100}$/) ? null : 'invalid APN';
};

export function plmn(v) {
	return (v === '' || re(v, /^[0-9]{5,6}$/)) ? null : 'invalid operator code';
};

export function iptype(v) {
	return v in [ 'ipv4', 'ipv6', 'ipv4v6' ] ? null : 'invalid IP type';
};

export function auth(v) {
	return v in [ 'none', 'pap', 'chap', 'mschapv2' ] ? null : 'invalid authentication type';
};

// mmcli takes user and password inside a "key=value,..." list
export function credential(v) {
	return re(v, /^[^,"'[:cntrl:]]{0,100}$/) ? null : 'invalid character in username or password';
};

export function pin(v) {
	return re(v, /^[0-9]{4,8}$/) ? null : 'PIN must be 4 to 8 digits';
};

export function puk(v) {
	return re(v, /^[0-9]{8}$/) ? null : 'PUK must be 8 digits';
};

export function ussd(v) {
	return re(v, /^[0-9*#]{1,64}$/) ? null : 'invalid USSD code';
};

export function ussd_reply(v) {
	return re(v, /^[^[:cntrl:]]{1,160}$/) ? null : 'invalid reply';
};

export function dtmf(v) {
	return re(v, /^[0-9A-D*#]{1,32}$/) ? null : 'invalid DTMF tones';
};

export function iccid(v) {
	return re(v, /^[0-9]{18,20}$/) ? null : 'invalid profile';
};

// The last digit is a check digit (Luhn), which catches most typing errors
export function imei(v) {
	if (!re(v, /^[0-9]{15}$/))
		return 'IMEI must be 15 digits';
	let sum = 0;
	for (let i = 0; i < 15; i++) {
		let d = ord(v, i) - 48;
		if (i % 2)
			d = d > 4 ? 2 * d - 9 : 2 * d;
		sum += d;
	}
	return sum % 10 ? 'wrong check digit: this is not a valid IMEI' : null;
};

export function profile_name(v) {
	return length(str(v) ?? '') <= 64 && re(v, /^[^[:cntrl:]]*$/) ? null : 'the name must have at most 64 characters';
};

export function confirmation(v) {
	return re(v, /^[ -~]{0,64}$/) ? null : 'invalid confirmation code';
};

export function at(v) {
	if (!re(v, /^[Aa][Tt][ -~]{0,200}$/))
		return 'command must start with AT and use printable ASCII';
	// Both put the T99W175 in emergency download mode, which needs special tools to leave
	let s = uc(replace(v, /[^0-9A-Za-z]/g, ''));
	if (index(s, 'USBSWITCH9008') >= 0 || index(s, 'USBSWITCH900E') >= 0)
		return 'this command can brick the modem and is blocked';
	return null;
};

// Returns { allowed, preferred } ready for UCI (both null = any), or { error }
export function mode(allowed, preferred, supported) {
	if (allowed === 'any')
		return { allowed: null, preferred: null };
	if (!re(allowed, /^[2-5]g(\|[2-5]g){0,3}$/))
		return { error: 'invalid mode' };

	let want = sort(split(allowed, '|'));
	let pref = (preferred == null || preferred === '' || preferred === 'none') ? null : preferred;

	// netifd refuses to bring the interface up without it
	if (length(want) > 1 && !pref)
		return { error: 'a mode with several technologies needs a preferred one' };

	for (let m in supported ?? [])
		if (join('|', m.allowed) == join('|', want) && m.preferred == pref)
			return { allowed: join('|', want), preferred: pref };

	return { error: 'the modem does not support this mode' };
};

export function bands(l, supported) {
	if (type(l) != 'array' || !length(l))
		return 'select at least one band';
	if (length(l) == 1 && l[0] === 'any')
		return null;
	for (let b in l)
		if (type(b) != 'string' || !(b in (supported ?? [])))
			return 'the modem does not support this band';
	return null;
};

export function pin_retries(retries, key) {
	let n = retries?.[key];
	return (n != null && n < 2) ? `${n} ${n == 1 ? 'try' : 'tries'} left; use a phone` : null;
};

export function clamp(v, lo, hi, def) {
	let n = match(`${v ?? ''}`, /^[0-9]+$/) ? int(v, 10) : null;
	return n == null ? def : (n < lo ? lo : (n > hi ? hi : n));
};

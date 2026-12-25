// Parsers for the Asterisk command line. No I/O here, so tests can import it.
'use strict';

// " cellular-trunk-reg/sip:host:5060   cellular-trunk-auth   Registered   (exp. 290s)"
export function registration(text) {
	for (let line in split(text ?? '', '\n')) {
		let m = match(line, /^ *cellular-trunk-reg\/[^ ]+ +[^ ]+ +([A-Za-z]+( [A-Za-z]+)*)/);
		if (m)
			return m[1];
	}
	return null;
};

// "  Contact:  101/sip:101@192.168.1.5:5060   a1b2c3d4e5 Avail   1.234"
export function contacts(text) {
	let r = {};
	for (let line in split(text ?? '', '\n')) {
		let m = match(line, /^ *Contact: +([0-9]{2,6})\/sips?:([^ ]+) +[0-9a-f]+ +([A-Za-z]+)/);
		if (!m)
			continue;
		let host = match(m[2], /@?([^@;]+)(;.*)?$/);
		r[m[1]] ??= [];
		push(r[m[1]], { address: host ? host[1] : m[2], reachable: m[3] != 'Unavail' });
	}
	return r;
};

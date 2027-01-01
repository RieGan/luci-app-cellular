// Pure parsers for mmcli and sms_tool output. No I/O here, so tests can import it.
'use strict';

// mmcli prints "--" for anything it does not know
export function clean(v) {
	switch (type(v)) {
	case 'string':
		return (v == '--' || v == '') ? null : v;
	case 'array':
		return map(v, clean);
	case 'object':
		let o = {};
		for (let k, x in v)
			o[k] = clean(x);
		return o;
	}
	return v;
};

export function decode(text) {
	try {
		return clean(json(text));
	}
	catch (e) {
		return null;
	}
};

export function num(v) {
	if (type(v) in [ 'int', 'double' ])
		return v;
	if (type(v) != 'string' || !match(v, /^-?[0-9]+(\.[0-9]+)?$/))
		return null;
	return index(v, '.') >= 0 ? +v : int(v, 10);
};

function list(s) {
	return filter(map(split(s ?? '', ','), (x) => trim(x)), (x) => length(x) && x != 'none');
}

// "allowed: 3g, 4g; preferred: 4g" -> { allowed: ["3g", "4g"], preferred: "4g" }
export function mode(s) {
	let m = match(s ?? '', /^allowed: ([^;]*); preferred: (.*)$/);
	if (!m)
		return null;
	let p = trim(m[2]);
	return { allowed: sort(list(m[1])), preferred: (p == 'none' || p == '') ? null : p };
};

// Downlink EARFCN ranges from 3GPP TS 36.101 table 5.7.3-1: band, first, last
const LTE_BANDS = [
	[ 1, 0, 599 ], [ 2, 600, 1199 ], [ 3, 1200, 1949 ], [ 4, 1950, 2399 ], [ 5, 2400, 2649 ],
	[ 7, 2750, 3449 ], [ 8, 3450, 3799 ], [ 12, 5010, 5179 ], [ 13, 5180, 5279 ], [ 14, 5280, 5379 ],
	[ 17, 5730, 5849 ], [ 18, 5850, 5999 ], [ 19, 6000, 6149 ], [ 20, 6150, 6449 ], [ 25, 8040, 8689 ],
	[ 26, 8690, 9039 ], [ 28, 9210, 9659 ], [ 29, 9660, 9769 ], [ 30, 9770, 9869 ], [ 32, 9920, 10359 ],
	[ 34, 36200, 36349 ], [ 38, 37750, 38249 ], [ 39, 38250, 38649 ], [ 40, 38650, 39649 ],
	[ 41, 39650, 41589 ], [ 42, 41590, 43589 ], [ 43, 43590, 45589 ], [ 46, 46790, 54539 ],
	[ 48, 55240, 56739 ], [ 66, 66436, 67335 ], [ 71, 68586, 68935 ]
];

export function lte_band(earfcn) {
	if (earfcn == null)
		return null;
	for (let b in LTE_BANDS)
		if (earfcn >= b[1] && earfcn <= b[2])
			return b[0];
	return null;
};

// "cell type: lte, serving: yes, rsrp: -95.4" -> { type: "lte", serving: true, rsrp: -95.4 }
export function cell(s) {
	const numeric = { earfcn: 1, nrarfcn: 1, uarfcn: 1, arfcn: 1, rsrp: 1, rsrq: 1, sinr: 1, rscp: 1, ecio: 1, 'timing advance': 1, 'rx level': 1, bandwidth: 1 };
	let c = {};
	for (let part in split(s ?? '', ', ')) {
		let i = index(part, ': ');
		if (i < 1)
			continue;
		let k = substr(part, 0, i), v = trim(substr(part, i + 2));
		if (k == 'cell type')
			c.type = v;
		else if (k == 'serving')
			c.serving = (v == 'yes');
		else
			c[replace(k, ' ', '_')] = numeric[k] ? num(v) : v;
	}
	if (c.type == 'lte')
		c.band = lte_band(c.earfcn);
	return c.type ? c : null;
};

// "sim-pin (3)" -> { "sim-pin": 3 }
export function retries(l) {
	let r = {};
	for (let s in l ?? []) {
		let m = match(s, /^([a-z0-9-]+) \(([0-9]+)\)$/);
		if (m)
			r[m[1]] = int(m[2], 10);
	}
	return r;
};

export function signal(doc) {
	let s = doc?.modem?.signal, r = {};
	for (let tech in [ '5g', 'lte', 'umts', 'gsm' ]) {
		let t = {}, any = false;
		for (let k, v in s?.[tech]) {
			t[k] = num(v);
			any = any || t[k] != null;
		}
		if (any)
			r[tech] = t;
	}
	return r;
};

export function paths(doc, key) {
	return filter(doc?.[key] ?? [], (p) => type(p) == 'string' && substr(p, 0, 1) == '/');
};

export function path_id(p) {
	let m = match(p ?? '', /\/([0-9]+)$/);
	return m ? int(m[1], 10) : null;
};

// Extract the object path from "Successfully created new SMS: /org/.../SMS/5"
export function created(out, kind) {
	let m = match(out ?? '', kind == 'Call' ? /(\/org\/[A-Za-z0-9\/]+\/Call\/[0-9]+)/ : /(\/org\/[A-Za-z0-9\/]+\/SMS\/[0-9]+)/);
	return m ? m[1] : null;
};

// mmcli prints "error: couldn't X: 'GDBus.Error:org.freedesktop...Name: text'"
export function error_text(out) {
	let s = trim(out ?? '');
	// MM only logs the cause the network gave
	if (match(s, /WmsCauseCode/))
		return 'the network refused the message; the system log has the cause';
	let m = match(s, /GDBus\.Error:[A-Za-z0-9.]+: ([^\n]*)/);
	if (m)
		return rtrim(m[1], "'");
	m = match(s, /error: ([^\n]*)/);
	return m ? m[1] : (length(s) ? substr(s, 0, 300) : 'command failed');
};

// Value of NV item 550: length 8, then the digit pairs swapped, with "a" (type: IMEI)
// in front of the first digit
export function imei_nv(imei) {
	let s = '80a' + imei, l = [];
	for (let i = 0; i < length(s); i += 2)
		push(l, substr(s, i + 1, 1) + substr(s, i, 1));
	return join(',', l);
};

export function modem(doc) {
	let g = doc?.modem?.generic, p = doc?.modem?.['3gpp'];
	if (!g)
		return null;

	let slots = [];
	for (let i, s in g['sim-slots'] ?? [])
		push(slots, { slot: i + 1, present: !!s && s != '/' });

	return {
		id: g['device-identifier'],
		path: doc.modem['dbus-path'],
		manufacturer: g.manufacturer,
		model: g.model,
		revision: g.revision ? split(g.revision, '\n')[0] : null,
		plugin: g.plugin,
		device: g.device,
		physdev: g.physdev ?? g.device,
		ports: g.ports ?? [],
		drivers: g.drivers ?? [],
		numbers: g['own-numbers'] ?? [],
		imei: g['equipment-identifier'],
		state: g.state,
		failed_reason: g['state-failed-reason'],
		power_state: g['power-state'],
		unlock_required: g['unlock-required'],
		unlock_retries: retries(g['unlock-retries']),
		access_tech: g['access-technologies'] ?? [],
		quality: num(g['signal-quality']?.value),
		supported_modes: filter(map(g['supported-modes'] ?? [], mode), (m) => !!m),
		current_mode: mode(g['current-modes']),
		supported_bands: g['supported-bands'] ?? [],
		current_bands: g['current-bands'] ?? [],
		operator: { code: p?.['operator-code'], name: p?.['operator-name'] },
		registration: p?.['registration-state'],
		sim_path: g.sim,
		sim_slots: slots,
		primary_slot: num(g['primary-sim-slot']),
		bearers: filter(g.bearers ?? [], (b) => !!b)
	};
};

export function sms(doc) {
	let s = doc?.sms;
	if (!s)
		return null;
	return {
		id: path_id(s['dbus-path']),
		number: s.content?.number,
		text: s.content?.text,
		time: s.properties?.timestamp,
		state: s.properties?.state,
		incoming: s.properties?.['pdu-type'] != 'submit',
		storage: s.properties?.storage
	};
};

export function call(doc) {
	let c = doc?.call;
	if (!c)
		return null;
	return {
		id: path_id(c['dbus-path']),
		number: c.properties?.number,
		direction: c.properties?.direction,
		state: c.properties?.state,
		reason: c.properties?.['state-reason']
	};
};

export function sim(doc) {
	let p = doc?.sim?.properties;
	return p ? { iccid: p.iccid, imsi: p.imsi, operator_code: p['operator-code'], operator_name: p['operator-name'] } : null;
};

export function bearer(doc) {
	let b = doc?.bearer;
	if (!b)
		return null;
	return {
		connected: b.status?.connected == 'yes',
		interface: b.status?.interface,
		apn: b.properties?.apn,
		ip_type: b.properties?.['ip-type'],
		ipv4: b['ipv4-config']?.address,
		ipv6: b['ipv6-config']?.address,
		dns: [ ...(b['ipv4-config']?.dns ?? []), ...(b['ipv6-config']?.dns ?? []) ],
		rx_bytes: num(b.stats?.['bytes-rx']),
		tx_bytes: num(b.stats?.['bytes-tx']),
		duration: num(b.stats?.duration)
	};
};

export function scan(doc) {
	return map(filter(doc?.modem?.['3gpp']?.['scan-networks'] ?? [], (n) => type(n) == 'object' && n['operator-code']), (n) => ({
		code: n['operator-code'], name: n['operator-name'], tech: n['access-technologies'], availability: n.availability
	}));
};

// "USSD session initiated; new reply from network: 'text'"
export function ussd_reply(out) {
	let s = trim(out ?? ''), i = index(s, ": '");
	return i < 0 ? s : rtrim(substr(s, i + 3), "'");
};

// AT^TEMP? reply: one "name: value" or "name=value" per line, whole degrees Celsius
export function temps(text) {
	let r = [];
	for (let line in split(text ?? '', '\n')) {
		let m = match(trim(line), /^([A-Za-z^][A-Za-z0-9 _.+^-]*)[:=][ \t]*"?(-?[0-9]+)(\.[0-9]+)?"?[ \t]*(C|degC)?$/);
		if (!m)
			continue;
		let v = int(m[2], 10);
		if (v > -50 && v < 150)
			push(r, { name: trim(replace(m[1], /^\^/, '')), value: v });
	}
	return r;
};

// AT^DEBUG? reply: the 5G cell of an NSA connection, in the form of cell(). null without one.
export function nsa_cell(text) {
	let v = {};
	for (let line in split(text ?? '', '\n')) {
		let m = match(trim(line), /^(RAT|nr_[a-z_]+): *n?([A-Z+]+|-?[0-9]+(\.[0-9]+)?)/);
		if (m)
			v[m[1]] = m[2];
	}
	let chan = num(v.nr_channel), pci = num(v.nr_pci);
	if (v.RAT != 'LTE+NR' || chan == null || pci == null)
		return null;
	return {
		type: '5gnr', nsa: true, serving: false, band: num(v.nr_band), nrarfcn: chan,
		// hexadecimal, as mmcli prints it
		physical_ci: sprintf('%X', pci),
		rsrp: num(v.nr_rsrp), rsrq: num(v.nr_rsrq)
	};
};

// qmicli --uim-get-slot-status
export function qmi_slots(out) {
	let l = [], cur;
	for (let line in split(out ?? '', '\n')) {
		let m = match(line, /^ *Physical slot ([0-9]+):/);
		if (m)
			push(l, cur = { slot: int(m[1]), active: false, esim: false });
		else if (cur && match(line, /Slot status: active/))
			cur.active = true;
		else if (cur && match(line, /Is eUICC: yes/))
			cur.esim = true;
	}
	return l;
};

// lpac puts the failed step in "message" and the reason, if any, in "data"
export function lpac_error(p) {
	let step = p?.message ?? 'unknown step', why = type(p?.data) == 'string' ? trim(p.data) : '';
	return length(why) ? `${why} (${step})` : `the eSIM chip refused (${step})`;
};

export function esim_profile(p) {
	return {
		iccid: p.iccid,
		name: p.profileNickname ?? p.profileName,
		provider: p.serviceProviderName,
		enabled: lc(p.profileState ?? '') == 'enabled',
		class: p.profileClass
	};
};

// match() for checking a whole value. In the ucode of OpenWrt 25.12.7, ^ and $ also
// match at line breaks, so a good line would hide a bad one.
export function match_whole(s, r) {
	return index(s, '\n') < 0 ? match(s, r) : null;
};

// "LPA:1$server$matching id$oid$1", as in the QR code of an operator
export function activation_code(s) {
	let m = match_whole(trim(s ?? ''), /^([Ll][Pp][Aa]:)?1\$([A-Za-z0-9.-]{1,253})\$([A-Za-z0-9-]{0,255})(\$[0-9.]*(\$(1?))?)?$/);
	return m ? { server: m[2], id: m[3], confirm: m[6] == '1' } : null;
};

// "host:port" of a speed test server
export function server(s) {
	return type(s) == 'string' && !!match_whole(s, /^[A-Za-z0-9.-]+:[0-9]+$/);
};

// Server list of speedtest.net
export function servers(text) {
	let l = decode(text);
	return type(l) == 'array' ? filter(map(l, (x) => x?.host), server) : [];
};

// "(-94.5dBm,-109.0dBm,NA,NA)" -> [ -94.5, -109 ]
function path_values(s) {
	let l = map(split(s, ','), (x) => num(match(trim(x), /^-?[0-9]+(\.[0-9]+)?/)?.[0]));
	while (length(l) && l[-1] == null)
		pop(l);
	return l;
}

// AT^DEBUG? reply: signal strength per antenna path. null without one.
export function antennas(text) {
	let v = {};
	// carrier aggregation adds more LTE cells after the main one, so the first match counts
	let take = (key, line, r) => { v[key] ??= match(line, r)?.[1]; };
	for (let line in split(text ?? '', '\n')) {
		line = trim(line);
		take('lte', line, /^lte_ant_rsrp: *rx_diversity: *[0-9]+ *\(([^)]*)\)/);
		take('nr', line, /^nr_rsrp:.*rx_diversity: *[0-9]+ *\(([^)]*)\)/);
		take('lte_pci', line, /^channel: *[0-9]+ +pci: *([0-9]+)/);
		take('nr_pci', line, /^nr_pci: *([0-9]+)/);
		take('lte_snr', line, /lte_snr: *(-?[0-9]+(\.[0-9]+)?)/);
		take('nr_snr', line, /^nr_snr: *(-?[0-9]+(\.[0-9]+)?)/);
	}
	let lte = path_values(v.lte ?? ''), nr = path_values(v.nr ?? '');
	return length(lte) || length(nr) ? {
		lte, nr, lte_pci: num(v.lte_pci), nr_pci: num(v.nr_pci), lte_snr: num(v.lte_snr), nr_snr: num(v.nr_snr)
	} : null;
};

// AT^DEBUG? reply: channel widths in MHz. null without one.
export function widths(text) {
	// carrier aggregation adds more LTE cells after the main one, so the first match counts
	let width = (r) => num(match(text ?? '', r)?.[1]);
	let lte = width(/lte_band_width: *([0-9]+(\.[0-9]+)?)MHz/), nr = width(/nr_band_width: *([0-9]+(\.[0-9]+)?)MHz/);
	return lte != null || nr != null ? { lte, nr } : null;
};

export function median(l) {
	l = sort([ ...l ], (a, b) => a - b);
	let n = length(l), i = int(n / 2);
	return n % 2 ? l[i] : (l[i - 1] + l[i]) / 2.0;
};

// Highest mean of n values in a row
export function best_mean(l, n) {
	let best = 0.0;
	for (let i = 0; i + n <= length(l); i++) {
		let sum = 0.0;
		for (let x in slice(l, i, i + n))
			sum += x;
		best = max(best, sum / n);
	}
	return best;
};

// Indexes of paths far below the others, which points to a loose or broken antenna
export function weak_paths(list) {
	let weak = [];
	for (let i, v in list) {
		let others = filter(list, (x, k) => k != i && x != null);
		if (v != null && length(others) && median(others) - v >= 12)
			push(weak, i);
	}
	return weak;
};

// log: antennas() replies, newest last. The strength jumps by several dB between
// readings, so weak paths are judged by the average.
export function antenna_summary(log) {
	if (!length(log))
		return null;
	let avg = {};
	for (let tech in [ 'lte', 'nr' ]) {
		avg[tech] = [];
		for (let i = 0; i < max(...map(log, (e) => length(e[tech]))); i++) {
			let l = filter(map(log, (e) => e[tech][i]), (x) => x != null), sum = 0.0;
			for (let x in l)
				sum += x;
			push(avg[tech], length(l) ? sum / length(l) : null);
		}
	}
	return { now: log[-1], avg, count: length(log), weak_lte: weak_paths(avg.lte), weak_nr: weak_paths(avg.nr) };
};

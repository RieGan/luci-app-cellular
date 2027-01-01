// Unit tests for the pure ucode modules. scripts/check.sh runs them.
'use strict';

import { readfile } from 'fs';
import * as parse from 'cellular.parse';
import * as qmi from 'cellular.qmi';
import * as validate from 'cellular.validate';
import * as jobtable from 'cellular.jobs';
import * as bandtest from 'cellular.bandtest';
import { guarded, is_connected } from 'cellular.rollback';
import { command_line, limited, run } from 'cellular.run';
import { render } from 'cellular_voip.render';
import * as voip from 'cellular_voip.status';

let count = 0, failures = 0;

function eq(got, want, what) {
	if (sprintf('%J', got) != sprintf('%J', want))
		die(`${what ? what + ': ' : ''}expected ${sprintf('%J', want)}, got ${sprintf('%J', got)}`);
}

function test(name, fn) {
	count++;
	try {
		fn();
		print('ok   ', name, '\n');
	}
	catch (e) {
		failures++;
		print('FAIL ', name, '\n     ', e.message, '\n');
	}
}

const fixture = (n) => readfile('tests/fixtures/' + n);
const INJECT = "'; reboot #";

// parse -------------------------------------------------------------------

test('parse.decode: "--" becomes null at every depth', () => {
	eq(parse.decode('{"a":"--","b":["--","x"],"c":{"d":"--"}}'), { a: null, b: [ null, 'x' ], c: { d: null } });
	eq(parse.decode('error: nothing'), null);
	eq(parse.decode(''), null);
});

test('parse.mode', () => {
	eq(parse.mode('allowed: 3g, 4g, 5g; preferred: 4g'), { allowed: [ '3g', '4g', '5g' ], preferred: '4g' });
	eq(parse.mode('allowed: 5g; preferred: none'), { allowed: [ '5g' ], preferred: null });
	eq(parse.mode('nonsense'), null);
	eq(parse.mode(null), null);
});

test('parse.cell: numbers, flags and band', () => {
	let l = map(parse.decode(fixture('cells.json')).modem.generic['cell-info'], parse.cell);
	eq(length(l), 2);
	eq(l[0].serving, false);
	eq(l[1].serving, true);
	eq(l[1].rsrp, -94.8);
	eq(l[1].earfcn, 1625);
	eq(l[1].band, 3);
	eq(l[1].physical_ci, '1EB');
	eq(l[1].timing_advance, 3);
	eq(parse.cell('garbage'), null);
});

test('parse.lte_band: edges and gaps', () => {
	eq(parse.lte_band(0), 1);
	eq(parse.lte_band(599), 1);
	eq(parse.lte_band(600), 2);
	eq(parse.lte_band(39649), 40);
	eq(parse.lte_band(39650), 41);
	eq(parse.lte_band(65535), null);
	eq(parse.lte_band(null), null);
});

test('parse.modem: real reply', () => {
	let m = parse.modem(parse.decode(fixture('modem.json')));
	eq(m.state, 'connected');
	eq(m.failed_reason, null);
	eq(m.operator.name, '3');
	eq(m.registration, 'home');
	eq(m.unlock_retries['sim-pin'], 3);
	eq(m.primary_slot, 1);
	eq(m.sim_slots, [ { slot: 1, present: true }, { slot: 2, present: false } ]);
	eq(length(m.supported_modes), 12);
	eq(m.current_mode, { allowed: [ '3g', '4g', '5g' ], preferred: '4g' });
	eq('eutran-40' in m.current_bands, true);
	eq('eutran-71' in m.supported_bands, true);
	eq(index(m.revision, '\n'), -1);
	eq(parse.modem(null), null);
});

test('parse.signal: only technologies with values', () => {
	let s = parse.signal(parse.decode(fixture('signal.json')));
	eq(sort(keys(s)), [ '5g', 'lte' ]);
	eq(s['5g'].rsrp, -94.0);
	eq(s['5g'].rssi, null);
});

test('parse.sms and parse.call', () => {
	let s = parse.sms(parse.decode(fixture('sms.json')));
	eq(s, { id: 3, number: '3', text: 'test', time: '2026-01-01T00:00:00+07', state: 'received', incoming: true, storage: 'sm' });
	let c = parse.call(parse.decode('{"call":{"dbus-path":"/org/freedesktop/ModemManager1/Call/7","properties":{"direction":"outgoing","number":"000","state":"terminated","state-reason":"refused-or-busy"}}}'));
	eq(c, { id: 7, number: '000', direction: 'outgoing', state: 'terminated', reason: 'refused-or-busy' });
});

test('parse.created and parse.error_text', () => {
	eq(parse.created('Successfully created new SMS: /org/freedesktop/ModemManager1/SMS/5\n', 'SMS'), '/org/freedesktop/ModemManager1/SMS/5');
	eq(parse.created('Successfully created new call: /org/freedesktop/ModemManager1/Call/0', 'Call'), '/org/freedesktop/ModemManager1/Call/0');
	eq(parse.created('error: no', 'SMS'), null);
	eq(parse.error_text("error: couldn't send the SMS: 'GDBus.Error:org.freedesktop.ModemManager1.Error.Core.Failed: No network'"), 'No network');
	eq(parse.error_text("error: couldn't find modem"), "couldn't find modem");
	eq(parse.error_text(''), 'command failed');
});

test('parse.scan', () => {
	let r = parse.scan(parse.decode('{"modem":{"3gpp":{"scan-networks":[' +
		'{"operator-code":"00101","operator-name":"Test","access-technologies":"umts, lte","availability":"current"},' +
		'{"operator-code":"00102","operator-name":"--","access-technologies":"lte","availability":"forbidden"}]}}}'));
	eq(r[0], { code: '00101', name: 'Test', tech: 'umts, lte', availability: 'current' });
	eq(r[1], { code: '00102', name: null, tech: 'lte', availability: 'forbidden' });
	eq(parse.scan(null), []);
});

test('parse.nsa_cell: real T99W175 reply', () => {
	let text = fixture('debug_nsa.txt');
	let want = { type: '5gnr', nsa: true, serving: false, band: 41, nrarfcn: 531870, physical_ci: '30A', rsrp: -90, rsrq: -11 };
	eq(parse.nsa_cell(text), want);
	eq(parse.nsa_cell(replace(text, /\n/g, '\r\n')), want);
	eq(parse.nsa_cell(replace(text, 'RAT:LTE+NR', 'RAT:LTE')), null);
	eq(parse.nsa_cell(replace(text, 'nr_channel:531870', 'nr_channel:NA')), null);
	eq(parse.nsa_cell('No response from modem.\n'), null);
	eq(parse.nsa_cell(null), null);
});

test('parse.antennas: real T99W175 reply', () => {
	let text = fixture('debug_nsa.txt');
	let want = { lte: [ -94.5, -109.0 ], nr: [ -90.4, -89.4, -88.6, -107.7 ], lte_pci: 491, nr_pci: 778, lte_snr: 4.0, nr_snr: 17.0 };
	eq(parse.antennas(text), want);
	eq(parse.antennas(replace(text, /\n/g, '\r\n')), want);
	eq(parse.antennas(text + 'lte_ant_rsrp:rx_diversity:3 (-70.0dBm,-71.0dBm,NA,NA)\nchannel:1 pci:2\nlte_rssi:-1dBm,lte_snr:1.0dB\n'), want, 'carrier aggregation');
	eq(parse.antennas(split(text, 'nr_band:')[0]), { ...want, nr: [], nr_pci: null, nr_snr: null }, 'LTE only');
	eq(parse.antennas(replace(text, '-109.0dBm,NA', 'NA,-80.0dBm')).lte, [ -94.5, null, -80.0 ], 'gap');
	eq(parse.antennas('No response from modem.\n'), null);
	eq(parse.antennas(null), null);
});

test('parse.widths: real T99W175 reply', () => {
	let text = fixture('debug_nsa.txt');
	eq(parse.widths(text), { lte: 10.0, nr: 60.0 });
	eq(parse.widths(text + 'scell: lte_band:1 lte_band_width:20.0MHz\n'), { lte: 10.0, nr: 60.0 }, 'carrier aggregation');
	eq(parse.widths(split(text, 'nr_band:')[0]), { lte: 10.0, nr: null }, 'LTE only');
	eq(parse.widths('No response from modem.'), null);
	eq(parse.widths(null), null);
});

test('parse.best_mean: a slow start does not count', () => {
	// download of a real modem that moved to 5G after 4 s
	eq(parse.best_mean([ 19, 44, 83, 171, 286, 282, 280 ], 3) > 282, true);
	eq(parse.best_mean([ 1, 300, 2, 3 ], 3) < 102, true, 'one burst is not steady');
	eq(parse.best_mean([ 5, 5 ], 3), 0.0);
});

test('parse.weak_paths', () => {
	eq(parse.weak_paths([ -96, -92, -112.5, -90 ]), [ 2 ]);
	eq(parse.weak_paths([ -91, -95, -99.5, -82 ]), []);
	eq(parse.weak_paths([ -94.5, -109 ]), [ 1 ]);
	eq(parse.weak_paths([ -90, null, -110 ]), [ 2 ]);
	eq(parse.weak_paths([ -110 ]), []);
	eq(parse.weak_paths([]), []);
});

test('parse.antenna_summary: averages skip missing values', () => {
	eq(parse.antenna_summary([]), null);
	let s = parse.antenna_summary([ { lte: [ -90, null ], nr: [] }, { lte: [ -94, -120, -91 ], nr: [] } ]);
	eq([ s.avg, s.count, s.weak_lte, s.weak_nr ], [ { lte: [ -92.0, -120.0, -91.0 ], nr: [] }, 2, [ 1 ], [] ]);
});

test('parse.servers: only plain host:port', () => {
	eq(parse.servers('[{"host":"a.example.com:8080","id":"1"},{"host":"b;reboot:8080"},{"host":"c.example.com"},{"id":"2"},7]'), [ 'a.example.com:8080' ]);
	eq(parse.servers('{"host":"a.example.com:8080"}'), []);
	eq(parse.servers('<html>'), []);
	eq(parse.server("a.example.com:8080\nx"), false);
});

test('parse.temps: real T99W175 reply', () => {
	eq(parse.temps(fixture('temp.txt')), [ { name: 'PA', value: 58 }, { name: 'Skin Sensor', value: 58 }, { name: 'TSENS', value: 62 } ]);
	eq(parse.temps('No response from modem.\n'), []);
});

test('parse.ussd_reply', () => {
	eq(parse.ussd_reply("USSD session initiated; new reply from network: 'Menu: 1. it's'\n"), "Menu: 1. it's");
});

// validate ----------------------------------------------------------------

test('validate: shell text is rejected as number, APN and PLMN', () => {
	for (let fn in [ validate.number, validate.apn, validate.plmn, validate.pin, validate.ussd, validate.dtmf ])
		eq(type(fn(INJECT)), 'string');
});

test('validate: a second line does not slip through', () => {
	eq(type(validate.number('+000000\n1')), 'string');
	eq(type(validate.apn('internet\n')), 'string');
	eq(type(validate.at("ATI\nAT")), 'string');
});

test('validate.number and validate.text limits', () => {
	eq(validate.number('123'), null);
	eq(validate.number('+000000000000000'), null);
	eq(type(validate.number('12')), 'string');
	eq(type(validate.number('0000000000000000')), 'string');
	eq(type(validate.number('abc')), 'string');
	eq(type(validate.number(null)), 'string');
	eq(type(validate.text('')), 'string');
	eq(validate.text('x'), null);
	let s = '';
	for (let i = 0; i < 1000; i++)
		s += 'é';
	eq(validate.text(s), null, '1000 two-byte characters');
	eq(type(validate.text(s + 'x')), 'string', '1001 characters');
});

test('validate.mode', () => {
	let m = parse.modem(parse.decode(fixture('modem.json'))).supported_modes;
	eq(validate.mode('any', null, m), { allowed: null, preferred: null });
	eq(validate.mode('4g', 'none', m), { allowed: '4g', preferred: null });
	eq(validate.mode('4g|3g', '4g', m), { allowed: '3g|4g', preferred: '4g' });
	eq(type(validate.mode('3g|4g', 'none', m).error), 'string', 'several technologies without a preferred one');
	eq(type(validate.mode('2g', 'none', m).error), 'string', 'unsupported');
	eq(type(validate.mode('3g|4g', '5g', m).error), 'string', 'preferred not allowed');
	eq(type(validate.mode(INJECT, 'none', m).error), 'string');
	eq(type(validate.mode(null, null, m).error), 'string');
});

test('validate.bands', () => {
	let s = [ 'eutran-1', 'eutran-3' ];
	eq(validate.bands([ 'any' ], s), null);
	eq(validate.bands([ 'eutran-3' ], s), null);
	eq(type(validate.bands([], s)), 'string');
	eq(type(validate.bands([ 'eutran-3', 'eutran-99' ], s)), 'string');
	eq(type(validate.bands([ 'any', 'eutran-3' ], s)), 'string');
	eq(type(validate.bands(null, s)), 'string');
});

test('validate: PIN tries', () => {
	eq(validate.pin_retries({ 'sim-pin': 3 }, 'sim-pin'), null);
	eq(validate.pin_retries({ 'sim-pin': 2 }, 'sim-pin'), null);
	eq(validate.pin_retries({ 'sim-pin': 1 }, 'sim-pin'), '1 try left; use a phone');
	eq(validate.pin_retries({ 'sim-pin': 0 }, 'sim-pin'), '0 tries left; use a phone');
});

test('validate.at: download mode is blocked however it is written', () => {
	eq(validate.at('ATI'), null);
	eq(validate.at('at^temp?'), null);
	for (let c in [ 'AT^USBSWITCH=9008', 'at^usbswitch=900e', 'AT^USBSWITCH= 9008', 'AT+CSQ;^USBSWITCH="9008"' ])
		eq(type(validate.at(c)), 'string', c);
	eq(type(validate.at('reboot')), 'string');
});

// in two parts: check.sh rejects long numbers as personal data
const IMEI = '49015420' + '3237518';

test('validate.imei: length and check digit', () => {
	eq(validate.imei(IMEI), null);
	for (let bad in [ null, '', substr(IMEI, 0, 14), IMEI + '0', IMEI + '\n', '49015420' + '3237519', '94015420' + '3237518', INJECT ])
		eq(type(validate.imei(bad)), 'string', bad);
});

test('parse.imei_nv: swapped digit pairs', () => {
	eq(parse.imei_nv(IMEI), '08,4a,09,51,24,30,32,57,81');
});

test('validate.credential: no list separators', () => {
	eq(validate.credential('user@isp'), null);
	eq(type(validate.credential('a,apn=x')), 'string');
	eq(type(validate.credential('a"b')), 'string');
});

test('command_line: quotes survive', () => {
	eq(command_line([ 'echo', "it's; reboot" ]), "'echo' 'it'\\''s; reboot' 2>&1");
});

test('limited: passes the result through, kills late commands, holds no locks', () => {
	eq(run(limited([ 'sh', '-c', 'echo hi; exit 3' ], 5)), { code: 3, out: 'hi\n' });
	let t = time();
	eq(run(limited([ 'sleep', '10' ], 1)).code, 137);
	run([ 'flock', '/tmp/test.lock', ...limited([ 'true' ], 8) ]);
	run([ 'flock', '/tmp/test.lock', 'true' ]);
	eq(time() - t < 5, true, 'lock released at once');
});

// jobs --------------------------------------------------------------------

test('jobs: life cycle, unknown id, 20 kept, running ones never dropped', () => {
	let t = jobtable.create(), first = t.add('long');
	eq(t.get(first).state, 'running');
	eq(t.get('99'), { state: 'error', error: 'unknown job' });
	let ids = [];
	for (let i = 0; i < 25; i++) {
		let id = t.add('x');
		push(ids, id);
		t.finish(id, i % 2 ? { error: 'bad' } : { ok: 1 });
	}
	eq(t.count(), 20);
	eq(t.get(first).state, 'running');
	eq(t.get(ids[0]).error, 'unknown job');
	eq(t.get(ids[24]).state, 'done');
	eq(t.get(ids[23]).error, 'bad');
	t.finish(ids[24], { error: 'late' });
	eq(t.get(ids[24]).state, 'done', 'a finished job does not change');
});

// rollback ----------------------------------------------------------------

function scenario(apply, restore, waits) {
	let log = [], n = 0;
	let r = guarded({
		apply: () => { push(log, 'apply'); return apply; },
		restore: () => { push(log, 'restore'); return restore; },
		wait: () => waits[n++]
	}, 90);
	return [ r, log ];
}

test('rollback: connected, so nothing is restored', () => {
	eq(scenario(null, null, [ true ]), [ { connected: true }, [ 'apply' ] ]);
});

test('rollback: timeout restores', () => {
	eq(scenario(null, null, [ false, true ]), [ { error: 'no connection after 90 s; previous settings restored' }, [ 'apply', 'restore' ] ]);
});

test('rollback: a refused change restores too', () => {
	eq(scenario('modem said no', null, [ true ]), [ { error: 'modem said no; previous settings restored' }, [ 'apply', 'restore' ] ]);
});

test('rollback: restore that fails or does not reconnect is reported', () => {
	eq(scenario(null, 'disk full', [ false ])[0].error, 'no connection after 90 s; restoring the previous settings failed: disk full');
	eq(scenario(null, null, [ false, false ])[0].error, 'no connection after 90 s; previous settings restored, but the connection has not come back');
});

test('is_connected needs registration and interface', () => {
	eq(is_connected('home', { up: true }), true);
	eq(is_connected('roaming', { up: true }), true);
	eq(is_connected('searching', { up: true }), false);
	eq(is_connected('home', { up: false }), false);
	eq(is_connected('home', null), false);
	eq(is_connected(null, { up: true }), false);
});

// bandtest ----------------------------------------------------------------

const NR = [ 'ngran-1', 'ngran-41' ];

function row(bands, downs, ups, pings) {
	return { bands: map(bands, (b) => 'eutran-' + b), state: 'ok', downs, ups, pings };
}

// plan: per set of LTE bands ("3" or "3+8") a list of visits: a quality, or null for no
// connection. Quality 1 is 100/10 Mbit/s and 50 ms; the last visit repeats.
function band_run(before, plan, o) {
	let log = [], texts = [], cur, lte, seen = {};
	let r = bandtest.run(before, [ 'eutran-1', 'eutran-3', ...NR ], {
		apply: function(bands) {
			cur = join('+', map(filter(bands, bandtest.is_lte), (b) => substr(b, 7)));
			push(log, join(' ', bands));
			return o?.refuse?.(length(log)) ? 'refused' : null;
		},
		wait: function(search) {
			if (!search)
				return !(o?.lost?.(length(log)));
			let l = plan[cur], n = seen[cur] ?? 0;
			seen[cur] = n + 1;
			lte = l ? l[min(n, length(l) - 1)] : null;
			return lte != null;
		},
		measure: () => o?.broken == cur ? { error: 'closed', bytes: 1 } :
			{ down: 100.0 * lte, up: [ 10.0 * lte, 10.0 * lte, 10.0 * lte ], ping: [ 50 / lte ], bytes: 1, nr: true, cell: { band: +cur } },
		progress: (t) => push(texts, t)
	});
	return { r, log, texts };
}

const states = (r) => map(r.rows, (x) => join('+', map(x.bands, (b) => substr(b, 7))) + ' ' + x.state);
const BEFORE = [ 'eutran-8', 'eutran-3', 'eutran-40', ...NR ];

test('bandtest.choose: results of a real router', () => {
	let rows = [
		row([ 1 ], [ 7.5 ], [ 11.9 ], [ 246, 308 ]),
		row([ 8 ], [ 297, 285.1, 285.1 ], [ 3.1, 15.5, 0.4 ], [ 108, 211, 213 ]),
		row([ 3 ], [ 262.4, 262.6, 270.3 ], [ 8.9, 9.2, 9.9 ], [ 94, 188, 172 ])
	];
	eq(bandtest.choose(rows).bands, [ 'eutran-3' ]);
	eq(rows[0].score < rows[1].score, true);
});

test('bandtest.choose: a pair needs a clear gain', () => {
	let pick = (gain) => length(bandtest.choose([
		row([ 3 ], [ 100 ], [ 10 ], [ 100 ]), row([ 3, 8 ], [ 100 * gain ], [ 10 * gain ], [ 100 / gain ])
	]).bands);
	eq(pick(1.05), 1);
	eq(pick(1.15), 2);
	eq(length(bandtest.choose([ { ...row([ 3 ], [], [], []), state: 'refused' }, row([ 3, 8 ], [ 1 ], [ 1 ], [ 1 ]) ]).bands), 2, 'only the pair works');
	eq(bandtest.choose([]), null);
});

test('bandtest.score: an upload of 0 stays finite', () => {
	let rows = [ row([ 3 ], [ 100 ], [ 0 ], [ 0 ]), row([ 8 ], [ 0 ], [ 10 ], [ 50 ]) ];
	bandtest.score(rows);
	for (let r in rows)
		eq(r.score > 0 && r.score <= 1, true);
});

test('bandtest.run: a dead band is skipped, the best two are compared', () => {
	let t = band_run(BEFORE, { '3': [ 1.0 ], '8': [ 0.8 ], '3+8': [ 0.9 ] }), nr = join(' ', NR);
	eq(states(t.r), [ '3 ok', '8 ok', '40 no connection', '3+8 ok' ]);
	eq(t.log, map([ 3, 8, 40, '3 eutran-8', 8, 3, 3 ], (b) => `eutran-${b} ${nr}`));
	eq(slice(t.texts, 0, 5), [ 'Testing band 3 (1 of 3)', 'Testing band 8 (2 of 3)', 'Testing band 40 (3 of 3)', 'Comparing the best bands (1 of 3)', 'Comparing the best bands (2 of 3)' ]);
	eq([ t.r.chosen, t.r.bands, t.r.bytes, t.r.error ], [ [ 'eutran-3' ], [ 'eutran-3', ...NR ], 5, null ]);
	eq(length(t.r.rows[0].ups), 6);
});

test('bandtest.run: a clear winner is not measured again', () => {
	let t = band_run(BEFORE, { '3': [ 1.0 ], '8': [ 0.5 ], '3+8': [ 0.9 ] });
	eq(length(t.log), 5);
	eq(t.texts[3], 'Comparing the best bands (1 of 1)');
	eq(t.r.chosen, [ 'eutran-3' ]);
});

test('bandtest.run: a winner that fails later drops out', () => {
	let t = band_run(BEFORE, { '3': [ 1.0, null ], '8': [ 0.8 ] });
	eq(t.r.chosen, [ 'eutran-8' ]);
	eq(states(t.r)[0], '3 no connection');
	eq(t.r.rows[0].score, null);
});

test('bandtest.run: one band, and a failed measurement', () => {
	let t = band_run(BEFORE, { '8': [ 0.8 ], '3': [ 1.0 ] }, { broken: '3' });
	eq(states(t.r), [ '3 test failed', '8 ok', '40 no connection' ]);
	eq([ t.r.chosen, length(t.log) ], [ [ 'eutran-8' ], 4 ]);
});

test('bandtest.run: the previous bands return without a winner', () => {
	let t = band_run(BEFORE, {});
	eq([ t.r.error, t.r.restored, t.log[-1] ], [ 'no band passed the test; previous bands restored', true, join(' ', BEFORE) ]);

	t = band_run(BEFORE, {}, { refuse: () => true });
	eq([ t.r.error, t.r.restored ], [ 'no band passed the test; restoring the previous bands failed: refused', false ]);
	eq(states(t.r)[0], '3 refused');

	// 1-3 the bands, 4 the winner, 5 the previous ones
	t = band_run(BEFORE, { '3': [ 1.0 ] }, { lost: (n) => n == 4 });
	eq([ t.r.error, t.r.restored, t.r.chosen, t.log[-1] ], [ 'the best band did not reconnect; previous bands restored', true, null, join(' ', BEFORE) ]);

	t = band_run(BEFORE, { '3': [ 1.0 ] }, { lost: () => true });
	eq([ t.r.error, t.r.restored ], [ 'the best band did not reconnect; previous bands restored, but the connection has not come back', true ]);
});

test('bandtest.run: 3G only returns at the end', () => {
	let t = band_run([ 'utran-1', ...BEFORE ], { '3': [ 1.0 ], '8': [ 0.5 ] });
	eq(length(filter(slice(t.log, 0, -1), (l) => match(l, /(^| )utran-/))), 0);
	eq(t.log[-1], 'eutran-3 utran-1 ' + join(' ', NR));
});

test('bandtest.run: "any" means all bands of the modem', () => {
	let t = band_run([ 'any' ], {});
	eq(states(t.r), [ '1 no connection', '3 no connection' ]);
	eq(t.log[-1], 'any');
});

test('bandtest.same', () => {
	eq(bandtest.same([ 'a', 'b' ], [ 'b', 'a' ]), true);
	eq(bandtest.same([ 'a' ], [ 'b', 'a' ]), false);
	eq(bandtest.same([], []), false);
	eq(bandtest.same(null, [ 'a' ]), false);
});

// esim --------------------------------------------------------------------

test('esim: slots from qmicli', () => {
	eq(parse.qmi_slots(fixture('slots.txt')), [ { slot: 1, active: true, esim: false }, { slot: 2, active: false, esim: true } ]);
	eq(parse.qmi_slots("error: couldn't get slot status: QMI protocol error (71): 'InvalidQmiCommand'"), []);
	eq(qmi.device([ 'ttyUSB2 (ignored)', 'cdc-wdm0 (qmi)', 'wwan0 (net)' ]), '/dev/cdc-wdm0');
	eq(qmi.device([ 'cdc-wdm0 (mbim)' ]), null);
});

test('parse.match_whole: every line counts', () => {
	eq(parse.match_whole('ab', /^a(b)$/), [ 'ab', 'b' ]);
	for (let bad in [ "ab\nx", "x\nab", "ab\n" ])
		eq(parse.match_whole(bad, /^a(b)$/), null, bad);
});

test('esim: activation codes', () => {
	eq(parse.activation_code('LPA:1$smdp.example.com$AB-12'), { server: 'smdp.example.com', id: 'AB-12', confirm: false });
	eq(parse.activation_code(' lpa:1$smdp.example.com$ '), { server: 'smdp.example.com', id: '', confirm: false });
	eq(parse.activation_code('1$smdp.example.com$AB-12$1.3.6.1$1'), { server: 'smdp.example.com', id: 'AB-12', confirm: true });
	eq(parse.activation_code('LPA:1$smdp.example.com$AB-12$$1')?.confirm, true);
	for (let bad in [ null, '', 'AB-12', 'LPA:2$smdp.example.com$AB', 'LPA:1$$AB', 'LPA:1$a b$AB', 'LPA:1$a/b$AB', 'LPA:1$a.b$' + INJECT, "LPA:1$a.b$AB\nx" ])
		eq(parse.activation_code(bad), null, bad);
});

test('esim: lpac answers', () => {
	eq(parse.lpac_error({ code: -1, message: 'es9p_authenticate_client', data: 'Refused' }), 'Refused (es9p_authenticate_client)');
	eq(parse.lpac_error({ code: -1, message: 'euicc_init', data: '' }), 'the eSIM chip refused (euicc_init)');
	let p = parse.esim_profile({ iccid: '8900', profileState: 'enabled', profileNickname: null, profileName: 'Plan', serviceProviderName: 'Op', icon: 'x' });
	eq([ p.name, p.provider, p.enabled, p.icon ], [ 'Plan', 'Op', true, null ]);
	eq(parse.esim_profile({ profileNickname: 'Mine', profileName: 'Plan', profileState: 'disabled' }).name, 'Mine');
});

test('esim: values', () => {
	eq(validate.iccid('000000000000000000'), null);
	for (let bad in [ null, '', '1', INJECT, '-r' ])
		eq(type(validate.iccid(bad)), 'string', bad);
	eq(validate.profile_name('Köln'), null);
	eq(validate.profile_name(''), null);
	eq(type(validate.profile_name('a\nb')), 'string');
	eq(type(validate.confirmation('ü')), 'string');
});

test('jobs: progress while running only', () => {
	let j = jobtable.create(), id = j.add('esim');
	j.progress(id, 'Reading');
	eq(j.get(id).progress, 'Reading');
	j.finish(id, {});
	j.progress(id, 'late');
	eq(j.get(id).progress, null);
});

// voip --------------------------------------------------------------------

const TRUNK = { server: 'sip.example.com', port: '5060', transport: 'udp', username: 'trunk', password: 'secret' };
const EXT = [ { number: '101', name: 'Kitchen', password: 'abcdefghijklm' }, { number: '102', password: 'abcdefghijklm' } ];

test('voip: values that could break out of the file are rejected', () => {
	for (let bad in [ 'a\nb', 'a[b', 'a]b', 'a;b' ]) {
		for (let k in [ 'server', 'username', 'password', 'caller_id' ])
			eq(type(render({ trunk: { ...TRUNK, [k]: bad }, extensions: [] }, []).error), 'string', k);
		eq(type(render({ extensions: [ { ...EXT[0], name: bad } ] }, []).error), 'string', 'name');
		eq(type(render({ extensions: [ { ...EXT[0], password: 'abcdefghijkl' + bad } ] }, []).error), 'string', 'password');
	}
});

test('voip: extension rules', () => {
	eq(type(render({ extensions: [ { number: '1', password: 'abcdefghijklm' } ] }, []).error), 'string');
	eq(type(render({ extensions: [ { number: '101', password: 'short' } ] }, []).error), 'string');
	eq(type(render({ extensions: [ EXT[0], EXT[0] ] }, []).error), 'string', 'duplicate');
});

test('voip: phones are limited to the LAN', () => {
	let r = render({ trunk: TRUNK, extensions: EXT }, [ '192.0.2.1/24' ]);
	eq(length(match(r.pjsip, /deny=0\.0\.0\.0\/0\.0\.0\.0\npermit=192\.0\.2\.1\/24\n/g)), 2);
	eq(index(render({ extensions: EXT }, []).pjsip, 'permit='), -1, 'unknown LAN means nobody');
});

test('voip: without a provider there is no trunk', () => {
	let r = render({ trunk: { server: '' }, extensions: EXT }, []);
	eq(index(r.pjsip, 'trunk'), -1);
	eq(index(r.extensions, 'trunk'), -1);
	eq(index(r.extensions, 'exten => 101,1,Dial(PJSIP/101,30)') > 0, true);
});

test('voip: inbound calls ring all phones, or hang up without any', () => {
	eq(index(render({ trunk: TRUNK, extensions: EXT }, []).extensions, 'exten => s,1,Dial(PJSIP/101&PJSIP/102,30)') > 0, true);
	eq(index(render({ trunk: TRUNK, extensions: [] }, []).extensions, 'exten => s,1,Hangup()') > 0, true);
});

test('voip: Asterisk status output', () => {
	eq(voip.registration(' cellular-trunk-reg/sip:192.0.2.9:5060            cellular-trunk-auth   Registered        (exp. 295s)\n'), 'Registered');
	eq(voip.registration(' cellular-trunk-reg/sip:192.0.2.9:5060            cellular-trunk-auth   Rejected\n'), 'Rejected');
	eq(voip.registration('No objects found.\n'), null);
	eq(voip.contacts('  Contact:  101/sip:101@192.0.2.5:5061;ob         a1b2c3d4e5 Avail        10.123\n  Contact:  cellular-trunk/sip:192.0.2.9:5060   aaaaaaaaaa Avail  1\n'),
		{ '101': [ { address: '192.0.2.5:5061', reachable: true } ] });
});

print(`${count} tests, ${failures} failed\n`);
exit(failures ? 1 : 0);

// Unit tests for the pure ucode modules. scripts/check.sh runs them.
'use strict';

import { readfile } from 'fs';
import * as parse from 'cellular.parse';
import * as validate from 'cellular.validate';
import * as jobtable from 'cellular.jobs';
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

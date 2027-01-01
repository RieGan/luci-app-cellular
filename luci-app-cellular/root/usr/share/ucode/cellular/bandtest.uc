// Finds the best LTE band by measuring each one. Everything that touches the modem is
// passed in, so tests can run this without one.
'use strict';

import { exp, log } from 'math';
import * as parse from 'cellular.parse';

// With two bands the modem may move to the worse one, so the gain must be clear
const PAIR_GAIN = 1.1;
// Below this share of the best score a second visit cannot sensibly change the order
const RETEST = 0.6;
// Mbit/s and ms: keeps the logarithm finite
const MIN_MBPS = 0.1, MIN_PING = 1.0;

// Sets down, up, ping and score of every row. The score is the geometric mean of three
// shares of the best value, so one very bad value cannot hide behind two good ones.
export function score(rows) {
	let ok = [];
	for (let r in rows) {
		let good = r.state == 'ok';
		r.down = good ? parse.median(r.downs) : null;
		r.up = good ? parse.median(r.ups) : null;
		r.ping = good ? parse.median(r.pings) : null;
		r.score = null;
		if (good)
			push(ok, r);
	}
	if (!length(ok))
		return;

	let speed = (v) => max(MIN_MBPS, v), ms = (v) => max(MIN_PING, v);
	let down = max(...map(ok, (r) => speed(r.down))), up = max(...map(ok, (r) => speed(r.up)));
	let ping = min(...map(ok, (r) => ms(r.ping)));
	for (let r in ok)
		r.score = exp((log(1.0 * speed(r.down) / down) + log(1.0 * speed(r.up) / up) + log(1.0 * ping / ms(r.ping))) / 3.0);
};

// Best first; only rows that passed
function ranked(rows) {
	score(rows);
	return sort(filter(rows, (r) => r.state == 'ok'), (a, b) => b.score - a.score);
}

// The row to use, or null
export function choose(rows) {
	let l = ranked(rows);
	let single = filter(l, (r) => length(r.bands) == 1)[0], pair = filter(l, (r) => length(r.bands) > 1)[0];
	return pair && (!single || pair.score >= PAIR_GAIN * single.score) ? pair : single;
};

export function is_lte(band) {
	return substr(band, 0, 7) == 'eutran-';
};

// The bands that `before` stands for
export function expand(before, supported) {
	return 'any' in before ? supported : before;
};

export function same(a, b) {
	return length(a) > 0 && length(b) > 0 && join(' ', sort([ ...a ])) == join(' ', sort([ ...b ]));
};

// before: the current bands; supported: all bands of the modem.
// d: { apply(bands): error|null, wait(search): bool, measure(): object, progress(text) }
// wait(true) may give up early on a band without a network.
export function run(before, supported, d) {
	let from = expand(before, supported);
	let num = (b) => int(split(b, '-')[1]);
	let lte = sort(filter(from, is_lte), (a, b) => num(a) - num(b));
	// 3G must not pass as a connection, so it only returns at the end
	let nr = filter(from, (b) => substr(b, 0, 6) == 'ngran-'), rest = filter(from, (b) => !is_lte(b));
	let rows = [], bytes = 0;

	let add = function(bands) {
		let r = { bands, state: null, downs: [], ups: [], pings: [] };
		push(rows, r);
		return r;
	};

	// a failed second visit counts too: an unreliable band drops out
	let visit = function(row) {
		if (d.apply([ ...row.bands, ...nr ])) {
			row.state = 'refused';
			return;
		}
		if (!d.wait(true)) {
			row.state = 'no connection';
			return;
		}
		let r = d.measure();
		bytes += r.bytes ?? 0;
		if (r.error) {
			row.state = 'test failed';
			return;
		}
		row.state = 'ok';
		push(row.downs, r.down);
		push(row.ups, ...r.up);
		push(row.pings, ...r.ping);
		row.nr = r.nr;
		row.cell = r.cell;
	};

	for (let i, b in lte) {
		d.progress(`Testing band ${num(b)} (${i + 1} of ${length(lte)})`);
		visit(add([ b ]));
	}

	// The load of a cell changes with time, so the best two are measured again in
	// reverse order
	let l = ranked(rows);
	if (length(l) > 1) {
		let a = l[0], b = l[1];
		let visits = [ add([ a.bands[0], b.bands[0] ]), ...(b.score >= RETEST * a.score ? [ b, a ] : []) ];
		for (let i, row in visits) {
			d.progress(`Comparing the best bands (${i + 1} of ${length(visits)})`);
			visit(row);
		}
	}

	let best = choose(rows), error = 'no band passed the test';
	// only needed for the median
	for (let r in rows)
		delete r.pings;

	if (best) {
		let bands = [ ...best.bands, ...rest ];
		d.progress('Turning on the best band');
		if (!d.apply(bands) && d.wait())
			return { rows, chosen: best.bands, bands, bytes };
		error = 'the best band did not reconnect';
	}

	d.progress('Restoring the previous bands');
	let err = d.apply(before);
	if (err)
		error += `; restoring the previous bands failed: ${err}`;
	else
		error += d.wait() ? '; previous bands restored' : '; previous bands restored, but the connection has not come back';
	return { error, rows, bytes, restored: !err };
};

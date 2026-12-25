// The one place that starts external commands.
'use strict';

import { popen } from 'fs';

function quote(s) {
	return "'" + replace(`${s}`, /'/g, "'\\''") + "'";
}

// Kills the command itself (exit code 137) after `seconds`. The timer must end with
// the command: a leftover sleep would keep inherited locks held.
const LIMIT = '"$@" & p=$!; ' +
	'(trap \'kill -9 $!; exit\' TERM; sleep $LIMIT & wait $! && kill -9 $p) >/dev/null 2>&1 & k=$!; ' +
	'wait $p; r=$?; kill $k 2>/dev/null; exit $r';

export function limited(argv, seconds) {
	return [ 'env', `LIMIT=${int(seconds)}`, 'sh', '-c', LIMIT, 'sh', ...argv ];
};

export function command_line(argv) {
	return join(' ', map(argv, quote)) + ' 2>&1';
};

export function run(argv) {
	let p = popen(command_line(argv), 'r');
	if (!p)
		return { code: 127, out: 'cannot start ' + argv[0] };
	let out = p.read('all') ?? '';
	return { code: p.close(), out };
};

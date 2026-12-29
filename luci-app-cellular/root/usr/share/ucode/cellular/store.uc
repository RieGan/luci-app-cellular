// Small JSON files that survive reboots and firmware upgrades (see lib/upgrade/keep.d).
'use strict';

import { readfile, writefile, rename, unlink, mkdir } from 'fs';

const DIR = '/etc/cellular';

// null for a missing or damaged file
export function load(name) {
	try {
		return json(readfile(`${DIR}/${name}.json`));
	}
	catch (e) {
		return null;
	}
};

export function save(name, value) {
	let file = `${DIR}/${name}.json`, tmp = file + '.new', text = sprintf('%J', value);
	mkdir(DIR, 0700);
	if (writefile(tmp, text) == length(text) && rename(tmp, file))
		return true;
	unlink(tmp);
	return false;
};

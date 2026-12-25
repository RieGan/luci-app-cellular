// Reads /etc/config/cellular_voip and the LAN addresses.
'use strict';

import { cursor } from 'uci';
import { connect } from 'ubus';

export function load() {
	let c = cursor(), exts = [];
	c.load('cellular_voip');
	c.foreach('cellular_voip', 'extension', (s) => push(exts, { number: s.number, name: s.name, password: s.password }));
	let lan = c.get('cellular_voip', 'main', 'lan') ?? 'lan';
	return {
		enabled: c.get('cellular_voip', 'main', 'enabled') == '1',
		lan: type(lan) == 'array' ? lan : split(lan, ' '),
		trunk: c.get_all('cellular_voip', 'trunk'),
		extensions: exts
	};
};

export function lan_addresses(names) {
	let bus = connect(), r = [];
	for (let n in names)
		for (let a in bus?.call(`network.interface.${n}`, 'status')?.['ipv4-address'] ?? [])
			push(r, { address: a.address, mask: a.mask });
	return r;
};

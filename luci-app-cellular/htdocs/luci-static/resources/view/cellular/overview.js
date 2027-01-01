'use strict';
'require view';
'require cellular.common as cellular';

// text-safe replacement, see cellular/common.js
var E = cellular.E;

// [ good from, usable from ] per value; below the second it is poor
var LIMITS = {
	rsrp: [ -90, -110 ],
	rsrq: [ -12, -17 ],
	snr: [ 13, 0 ],
	rssi: [ -65, -85 ],
	rscp: [ -85, -100 ],
	ecio: [ -8, -14 ]
};

function rate(key, v) {
	var l = LIMITS[key];
	if (v == null || !l)
		return null;
	return v >= l[0] ? cellular.COLOR_OK : v >= l[1] ? cellular.COLOR_WARN : cellular.COLOR_BAD;
}

function value(key, v, unit) {
	if (v == null)
		return E('span', {}, '—');
	return E('strong', { 'style': 'color:' + (rate(key, v) || 'inherit') }, '%s %s'.format(Math.round(v * 10) / 10, unit));
}

function bars(quality) {
	var on = quality == null ? 0 : Math.max(1, Math.min(5, Math.ceil(quality / 20)));
	var color = on >= 4 ? cellular.COLOR_OK : on >= 2 ? cellular.COLOR_WARN : cellular.COLOR_BAD;
	return E('span', {
		'style': 'display:inline-flex;align-items:flex-end;gap:3px;height:1.6em;vertical-align:text-bottom',
		'role': 'img',
		'aria-label': _('Signal %s of 5').format(on)
	}, [ 1, 2, 3, 4, 5 ].map(function(i) {
		return E('span', { 'style': 'width:6px;border-radius:1px;height:%d%%;background:%s;opacity:%s'.format(i * 20, i <= on ? color : 'currentColor', i <= on ? 1 : 0.2) });
	}));
}

var header = cellular.header, dataRow = cellular.dataRow;

return view.extend({
	handleSave: null,
	handleSaveApply: null,
	handleReset: null,

	load: function() {
		return cellular.status(true);
	},

	renderSignal: function(m) {
		var titles = [ _('Technology'), 'RSRP', 'RSRQ', 'SNR', 'RSSI' ], rows = [];
		var s = m.signal || {};
		if (s['5g'])
			rows.push(dataRow(titles, [ '5G NR', value('rsrp', s['5g'].rsrp, 'dBm'), value('rsrq', s['5g'].rsrq, 'dB'), value('snr', s['5g'].snr, 'dB'), value('rssi', s['5g'].rssi, 'dBm') ]));
		if (s.lte)
			rows.push(dataRow(titles, [ 'LTE', value('rsrp', s.lte.rsrp, 'dBm'), value('rsrq', s.lte.rsrq, 'dB'), value('snr', s.lte.snr, 'dB'), value('rssi', s.lte.rssi, 'dBm') ]));
		if (s.umts)
			rows.push(dataRow(titles, [ 'UMTS', [ value('rscp', s.umts.rscp, 'dBm'), ' (RSCP)' ], [ value('ecio', s.umts.ecio, 'dB'), ' (Ec/Io)' ], '—', value('rssi', s.umts.rssi, 'dBm') ]));
		if (s.gsm)
			rows.push(dataRow(titles, [ 'GSM', '—', '—', '—', value('rssi', s.gsm.rssi, 'dBm') ]));
		if (!rows.length)
			return E('p', {}, _('No signal values yet.'));
		return cellular.wide([ header(titles) ].concat(rows));
	},

	renderCells: function(m) {
		// cells in use first: the serving cell, then the 5G cell added to it
		var rank = function(c) { return c.serving ? 2 : c.nsa ? 1 : 0; };
		var cells = (m.cells || []).slice().sort(function(a, b) {
			return rank(b) - rank(a) || (b.rsrp || -999) - (a.rsrp || -999);
		});
		if (!cells.length)
			return E('p', {}, _('The modem reports no cells.'));
		var titles = [ _('Type'), _('Band'), _('Channel'), 'PCI', _('Cell ID'), 'RSRP', 'RSRQ' ];
		return cellular.wide([ header(titles) ].concat(cells.map(function(c) {
			var chan = c.earfcn != null ? c.earfcn : c.nrarfcn != null ? c.nrarfcn : c.uarfcn != null ? c.uarfcn : c.arfcn;
			return dataRow(titles, [
				cellular.tech(c.type) + (c.serving ? ' (' + _('serving') + ')' : c.nsa ? ' (NSA)' : ''),
				c.band ? (c.type == '5gnr' ? 'n' : 'B') + c.band : '—',
				cellular.dash(chan),
				c.physical_ci ? String(parseInt(c.physical_ci, 16)) : '—',
				cellular.dash(c.ci),
				value('rsrp', c.rsrp, 'dBm'),
				value('rsrq', c.rsrq, 'dB')
			]);
		})));
	},

	renderTower: function(m) {
		var c = cellular.servingCell(m), t = cellular.tower(c);
		if (!t)
			return E('p', {}, _('The modem does not report the tower ID.'));
		var w = m.widths || {}, nr = (m.cells || []).filter(function(x) { return x.nsa; })[0];
		var pci = function(x) { return x.physical_ci ? String(parseInt(x.physical_ci, 16)) : '—'; };
		var mhz = function(v) { return v == null ? null : v + ' MHz'; };
		var list = function(l) { return l.filter(function(x) { return x; }).join(', ') || '—'; };
		return [
			cellular.table([
				[ _('Tower number (eNB)'), E('strong', {}, String(t.enb)) ],
				[ _('Sector'), String(t.sector) ],
				[ _('Network'), cellular.dash(c.operator_id) ],
				[ _('Area code (TAC)'), c.tac ? '%d (%s hex)'.format(parseInt(c.tac, 16), c.tac) : '—' ],
				[ _('Band'), list([ c.band ? 'B' + c.band : null, c.earfcn == null ? null : _('channel %d').format(c.earfcn), mhz(w.lte) ]) ],
				[ 'PCI', pci(c) ],
				[ _('Distance'), t.km == null ? '—' : [ _('about %s km').format(t.km), E('div', { 'class': 'cbi-value-description' }, _('Steps of 150 m; reflections can make it look farther.')) ] ],
				[ _('5G cell'), nr ? list([ nr.band ? 'n' + nr.band : null, mhz(w.nr), 'PCI ' + pci(nr) ]) : '—' ]
			]),
			t.map ? E('p', {}, [
				E('a', { 'href': t.map, 'target': '_blank', 'rel': 'noopener noreferrer' }, _('Find it on CellMapper')), E('br'),
				_('The link sends only the network code. Search there for the tower number.')
			]) : null
		];
	},

	renderBody: function(st) {
		var m = cellular.pick(st);
		if (!m)
			return cellular.noModem(st);

		var n = m.network, b = m.bearer || {}, sim = m.sim || {};
		var op = m.operator || {};
		var color = m.state == 'connected' ? cellular.COLOR_OK : m.state == 'failed' ? cellular.COLOR_BAD : cellular.COLOR_WARN;
		var up = n && n.uptime != null ? '%t'.format(n.uptime) : null;
		var temp = m.temperature;
		var group = function(prefix) {
			return (m.current_bands || []).filter(function(x) { return x.indexOf(prefix) == 0; }).map(cellular.band)
				.sort(function(x, y) { return parseInt(x.slice(1)) - parseInt(y.slice(1)); }).join(', ') || '—';
		};

		return E('div', {}, [
			st.error ? E('div', { 'class': 'alert-message warning' }, st.error) : E([]),
			cellular.section(_('Connection'), cellular.table([
				[ _('Operator'), E('strong', {}, op.name || op.code ? '%s (%s)'.format(op.name || '?', op.code || '?') : '—') ],
				[ _('State'), [ E('strong', { 'style': 'color:' + color }, cellular.dash(m.state)), m.registration == 'roaming' ? ' (' + _('roaming') + ')' : '', m.failed_reason ? ' — ' + m.failed_reason : '' ] ],
				[ _('Technology'), (m.access_tech || []).map(cellular.tech).join(' + ') || '—' ],
				[ _('Signal'), [ bars(m.quality), ' ', m.quality == null ? '—' : m.quality + ' %' ] ],
				n ? [ _('Interface'), [ E('a', { 'href': L.url('admin/network/network') }, n.name), ' ', n.up ? _('up') : n.pending ? _('connecting') : _('down'), up ? ' (' + up + ')' : '', n.errors.length ? ' — ' + n.errors.join(', ') : '' ] ]
					: [ _('Interface'), [ _('No interface uses this modem. Create one with protocol ModemManager in '), E('a', { 'href': L.url('admin/network/network') }, _('Network → Interfaces')), '.' ] ],
				n ? [ _('IP address'), n.ipv4.concat(n.ipv6).join(', ') || '—' ] : null,
				[ _('APN'), cellular.dash(b.apn || (n && n.apn)) ],
				n && n.rx_bytes != null ? [ _('Received / sent'), '%1024.1mB / %1024.1mB'.format(n.rx_bytes, n.tx_bytes) ] : null,
				temp ? [ _('Modem temperature'), [ E('strong', {}, temp.max + ' °C'), ' (' + temp.list.map(function(t) { return t.name + ' ' + t.value + ' °C'; }).join(', ') + ')' ] ] : null
			])),
			cellular.section(_('Signal quality'), this.renderSignal(m)),
			cellular.section(_('Tower'), this.renderTower(m)),
			cellular.section(_('Cells'), this.renderCells(m)),
			cellular.section(_('Modem and SIM'), cellular.table([
				[ _('Modem'), cellular.name(m) ],
				[ _('Firmware'), cellular.dash(m.revision) ],
				[ 'IMEI', cellular.dash(m.imei) ],
				[ _('SIM operator'), cellular.dash(sim.operator_name || sim.operator_code) ],
				[ 'ICCID', cellular.dash(sim.iccid) ],
				[ 'IMSI', cellular.dash(sim.imsi) ],
				m.numbers.length ? [ _('Own number'), m.numbers.join(', ') ] : null,
				[ _('Allowed mode'), cellular.modeName(m.current_mode) ],
				[ _('Enabled 3G bands'), group('utran-') ],
				[ _('Enabled 4G bands'), group('eutran-') ],
				[ _('Enabled 5G bands'), group('ngran-') ],
				[ _('SMS stored'), String(m.sms_count) ]
			]))
		]);
	},

	render: function(st) {
		var self = this, box = E('div'), top = E('div');
		var draw = function(s) {
			st = s;
			self.drawn = cellular.stamp(s);
			cellular.content(top, cellular.modemSelect(st, function() { draw(st); }));
			cellular.content(box, self.renderBody(st));
		};
		draw(st);
		cellular.poll(function() {
			return cellular.status(true).then(function(s) {
				if (cellular.stamp(s) != self.drawn)
					draw(s);
			});
		}, 5);
		return E([], [ E('h2', {}, _('Cellular')), top, box ]);
	}
});

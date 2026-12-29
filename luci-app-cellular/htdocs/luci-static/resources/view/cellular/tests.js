'use strict';
'require view';
'require poll';
'require cellular.common as cellular';

// text-safe replacement, see cellular/common.js
var E = cellular.E;

function mbps(v) {
	return cellular.dash(v, 'Mbit/s');
}

function ms(v) {
	return cellular.dash(v, 'ms');
}

function dbm(v) {
	return v == null ? '—' : '%.1f dBm'.format(v);
}

function when(seconds) {
	return new Date(seconds * 1000).toLocaleString();
}

function differs(saved, current) {
	return saved != null && current != null && saved != current;
}

return view.extend({
	handleSave: null,
	handleSaveApply: null,
	handleReset: null,

	load: function() {
		return Promise.all([
			cellular.status(true),
			L.resolveDefault(cellular.api.speed_history(), {}),
			L.resolveDefault(cellular.api.antenna_saved(), {})
		]);
	},

	runTest: function() {
		var self = this, m = cellular.pick(this.st), title = _('Speed test');
		cellular.run(cellular.api.speedtest(m ? m.id : ''), title).then(function(r) {
			cellular.content(self.result, [
				cellular.table([
					[ _('Download'), E('strong', {}, mbps(r.down_mbps)) ],
					[ _('Upload'), E('strong', {}, mbps(r.up_mbps)) ],
					[ _('Ping, idle'), ms(r.idle_ms) ],
					[ _('Ping during download'), _('%s, at most %s').format(ms(r.down_ms), ms(r.down_max_ms)) ],
					[ _('Ping during upload'), _('%s, at most %s').format(ms(r.up_ms), ms(r.up_max_ms)) ],
					[ _('Data used'), '%1024.1mB'.format(r.bytes) ]
				]),
				r.saved === false ? E('div', { 'class': 'alert-message warning' }, _('The result could not be stored in the history.')) : null
			]);
			return cellular.api.speed_history().then(function(h) { self.drawHistory(h.tests); });
		}).catch(function() {});
	},

	drawHistory: function(tests) {
		var titles = [ _('Date'), _('Download'), _('Upload'), _('Ping idle / down / up'), _('Technology'), _('5G SNR'), _('Server') ];
		cellular.content(this.history, !(tests || []).length ? E('p', {}, _('No tests yet.')) :
			cellular.wide([ cellular.header(titles) ].concat(tests.slice().reverse().map(function(t) {
				return cellular.dataRow(titles, [
					when(t.time), mbps(t.down_mbps), mbps(t.up_mbps),
					[ t.idle_ms, t.down_ms, t.up_ms ].map(function(v) { return cellular.dash(v); }).join(' / ') + ' ms',
					(t.tech || []).map(cellular.tech).join(' + ') || '—',
					cellular.dash(t.nr_snr, 'dB'),
					cellular.dash(t.server)
				]);
			}))));
	},

	antennaRows: function(a, titles) {
		var saved = this.saved || {}, rows = [];
		[ [ 'lte', 'LTE', a.weak_lte ], [ 'nr', '5G', a.weak_nr ] ].forEach(function(t) {
			a.avg[t[0]].forEach(function(avg, i) {
				var before = (saved[t[0]] || [])[i], diff = avg == null || before == null ? null : avg - before;
				var weak = t[2].indexOf(i) >= 0;
				rows.push(cellular.dataRow(titles, [
					[ t[1] + ' ' + (i + 1), weak ? E('div', { 'style': 'color:' + cellular.COLOR_BAD }, _('weak: check the plug and cable')) : null ],
					dbm(a.now[t[0]][i]),
					weak ? E('strong', { 'style': 'color:' + cellular.COLOR_BAD }, dbm(avg)) : dbm(avg),
					dbm(before),
					diff == null ? '—' : '%s%.1f dB'.format(diff > 0 ? '+' : '', diff)
				]));
			});
		});
		return rows;
	},

	renderAntennas: function() {
		var self = this, st = this.st, m = cellular.pick(st);
		var missing = cellular.noAt(st, m, _('Turn on "AT port" on the Advanced page to use this on your modem.'));
		if (missing)
			return missing;
		var a = m.antennas, saved = this.saved;
		if (!a)
			return E('p', {}, _('Waiting for the first reading…'));

		var titles = [ _('Path'), _('Now'), _('Average'), _('Saved'), _('Difference') ];
		return [
			cellular.wide([ cellular.header(titles) ].concat(this.antennaRows(a, titles))),
			E('p', {}, _('Average of %d readings. Path numbers are not the numbers printed next to the antenna sockets.').format(a.count)),
			saved ? E('p', {}, _('Saved: %s').format(when(saved.time))) : null,
			saved && (differs(saved.lte_pci, a.now.lte_pci) || differs(saved.nr_pci, a.now.nr_pci)) ?
				E('div', { 'class': 'alert-message warning' }, _('Saved on another cell, so the difference may not come from the antennas.')) : null,
			cellular.button(_('Save as "before"'), 'cbi-button-action', function() {
				cellular.run(cellular.api.antenna_save(m.id), _('Antennas'), null, true).then(function(r) {
					self.saved = r.saved;
					self.drawAntennas();
				}).catch(function() {});
			})
		];
	},

	drawAntennas: function() {
		cellular.content(this.antennas, this.renderAntennas());
	},

	render: function(data) {
		var self = this;
		this.st = data[0];
		this.saved = data[2].saved;
		this.result = E('div');
		this.history = E('div');
		this.antennas = E('div');
		this.drawHistory(data[1].tests);
		this.drawAntennas();

		// built once: redrawing it would close an open list
		var select = cellular.modemSelect(this.st, function() { self.drawAntennas(); });
		poll.add(function() {
			return cellular.status(true).then(function(st) {
				self.st = st;
				self.drawAntennas();
			});
		}, 5);

		return E([], [
			E('h2', {}, _('Tests')),
			select,
			cellular.section(_('Speed test'), [
				E('p', {}, _('Measures speed and ping over the modem, also when another connection is the main one.')),
				cellular.button(_('Start'), 'cbi-button-action', function() {
					cellular.confirm(_('Speed test'), _('The test uses mobile data: up to about 400 MB on a fast connection. It takes about 30 seconds.'), _('Start'), function() { self.runTest(); });
				}),
				this.result
			]),
			cellular.section(_('History'), this.history),
			cellular.section(_('Antennas'), this.antennas)
		]);
	}
});

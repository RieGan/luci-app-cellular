'use strict';
'require baseclass';
'require rpc';
'require ui';
'require dom';
'require poll';

var COLOR_OK = '#2e9e44', COLOR_WARN = '#e69500', COLOR_BAD = '#d93025';

// LuCI's E() parses a plain string child as HTML and does not accept nested lists.
// Everything here goes through this instead: strings always become text, because
// SMS, operator names and AT replies come from outside.
var luciE = window.E;

function flat(children) {
	return [].concat(children).reduce(function(l, c) {
		return l.concat(Array.isArray(c) ? flat(c) : c == null ? [] : [ c ]);
	}, []);
}

function E(tag, attrs, children) {
	if (Array.isArray(tag))
		return luciE([], flat(attrs == null ? [] : attrs));
	return luciE(tag, attrs || {}, flat(children == null ? [] : children));
}

function declare(method, params) {
	return rpc.declare({ object: 'cellular', method: method, params: params, expect: { '': {} }, reject: true });
}

var api = {
	status: declare('status', [ 'live' ]),
	job: declare('job', [ 'id' ]),
	set_mode: declare('set_mode', [ 'modem', 'allowed', 'preferred' ]),
	set_bands: declare('set_bands', [ 'modem', 'bands' ]),
	scan: declare('scan', [ 'modem' ]),
	set_operator: declare('set_operator', [ 'modem', 'plmn' ]),
	set_apn: declare('set_apn', [ 'modem', 'apn', 'iptype', 'auth', 'username', 'password', 'allow_roaming' ]),
	power: declare('power', [ 'modem', 'op' ]),
	sim: declare('sim', [ 'modem', 'op', 'pin', 'new_pin', 'puk', 'slot' ]),
	esim_info: declare('esim_info', [ 'modem' ]),
	esim: declare('esim', [ 'modem', 'op', 'iccid', 'name', 'code', 'confirmation', 'apn', 'slot' ]),
	sms_list: declare('sms_list', [ 'modem' ]),
	sms_send: declare('sms_send', [ 'modem', 'number', 'text' ]),
	sms_delete: declare('sms_delete', [ 'modem', 'ids' ]),
	ussd: declare('ussd', [ 'modem', 'op', 'text' ]),
	call: declare('call', [ 'modem', 'op', 'id', 'number', 'tones' ]),
	set_imei: declare('set_imei', [ 'modem', 'imei' ]),
	at_command: declare('at_command', [ 'modem', 'cmd' ]),
	speedtest: declare('speedtest', [ 'modem' ]),
	speed_history: declare('speed_history', []),
	antenna_save: declare('antenna_save', [ 'modem' ]),
	antenna_saved: declare('antenna_saved', []),
	band_test: declare('band_test', [ 'modem' ]),
	band_result: declare('band_result', [])
};

function delay(ms) {
	return new Promise(function(resolve) { window.setTimeout(resolve, ms); });
}

function waitJob(id, progress, lost) {
	return L.resolveDefault(api.job(id), null).then(function(j) {
		// a lost reply is not a failed job: ask again for a while
		if (!j && lost >= 20)
			throw new Error(_('The cellular service stopped answering.'));
		if (j && j.progress)
			progress(j.progress);
		if (!j || j.state == 'running')
			return delay(1000).then(function() { return waitJob(id, progress, j ? 0 : (lost || 0) + 1); });
		if (j.state == 'error')
			throw new Error(j.error);
		return j.result || {};
	});
}

return baseclass.extend({
	api: api,
	E: E,

	// Same rules as E() for replacing the content of a node
	content: function(node, children) {
		dom.content(node, flat(children));
	},

	COLOR_OK: COLOR_OK,
	COLOR_WARN: COLOR_WARN,
	COLOR_BAD: COLOR_BAD,

	readonly: function() {
		return !L.hasViewPermission();
	},

	status: function(live) {
		return api.status(!!live).catch(function() {
			return { modems: [], error: _('The cellular service is not running. Enable it with "/etc/init.d/cellular enable; /etc/init.d/cellular start".') };
		});
	},

	// Runs fn regularly, but not in a hidden tab: asking keeps the modem busy
	poll: function(fn, seconds) {
		poll.add(function() { return document.hidden ? Promise.resolve() : fn(); }, seconds);
	},

	// Same text, same content: then there is nothing to redraw
	stamp: function(st) {
		var m = this.pick(st);
		return JSON.stringify([ st.updated, st.error, m && m.id ]);
	},

	// The modem shown on every page; remembered while the browser tab is open
	pick: function(st) {
		var id = window.sessionStorage.getItem('cellular.modem');
		var list = st.modems || [];
		return list.filter(function(m) { return m.id == id; })[0] || list[0] || null;
	},

	modemSelect: function(st, onchange) {
		var self = this, list = st.modems || [];
		if (list.length < 2)
			return E([]);
		var cur = this.pick(st);
		return E('p', {}, [
			E('label', { 'for': 'cellular-modem' }, _('Modem') + ': '),
			E('select', {
				'id': 'cellular-modem',
				'class': 'cbi-input-select',
				'change': function(ev) {
					window.sessionStorage.setItem('cellular.modem', ev.target.value);
					onchange();
				}
			}, list.map(function(m) {
				return E('option', { 'value': m.id, 'selected': m == cur ? '' : null }, self.name(m));
			}))
		]);
	},

	name: function(m) {
		var maker = m.manufacturer, model = m.model || '';
		if (maker && model.toLowerCase().indexOf(maker.toLowerCase()) != 0)
			model = maker + ' ' + model;
		return model.trim() || _('Unknown modem');
	},

	noModem: function(st) {
		var text = st.error && st.error != 'starting' ? st.error :
			(st.error ? _('Starting, waiting for the modem…') : _('No modem found. ModemManager lists none.'));
		return E('div', { 'class': 'alert-message warning' }, E('p', {}, text));
	},

	// Why the modem has no AT port, or null when it has one. hint: where to turn it on
	noAt: function(st, m, hint) {
		if (!m)
			return this.noModem(st);
		if (m.caps.at)
			return null;
		return E('p', {}, m.at_supported ?
			(st.at_bind ? _('The AT port is not ready yet. This takes up to a minute after turning it on.') : hint) :
			_('Only available on the Foxconn T99W175 / Dell DW5930e connected over USB.'));
	},

	// Runs a method that replies { job } or { error }; shows progress and the outcome
	run: function(promise, title, note, quiet) {
		var step = E('p', { 'class': 'spinning' }, _('Please wait…'));
		if (!quiet)
			ui.showModal(title, [
				step,
				note ? E('p', {}, note) : E([])
			]);
		return promise.then(function(r) {
			if (r.error)
				throw new Error(r.error == 'busy' ? _('Another change is still running. Try again when it has finished.') : r.error);
			return r.job ? waitJob(r.job, function(text) { step.textContent = _(text) + '…'; }) : r;
		}).then(function(result) {
			if (!quiet)
				ui.hideModal();
			return result;
		}, function(e) {
			if (!quiet)
				ui.hideModal();
			ui.addNotification(title, E('p', {}, e.message || String(e)), 'danger');
			throw e;
		});
	},

	confirm: function(title, text, label, action) {
		ui.showModal(title, [
			E('p', {}, text),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')), ' ',
				E('button', { 'class': 'btn cbi-button-negative', 'click': function() { ui.hideModal(); action(); } }, label)
			])
		]);
	},

	button: function(label, cls, fn) {
		return E('button', {
			'class': 'btn cbi-button ' + (cls || ''),
			'disabled': this.readonly() ? '' : null,
			'click': function(ev) { ev.preventDefault(); fn(ev); }
		}, label);
	},

	field: function(label, node, descr) {
		return E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, label),
			E('div', { 'class': 'cbi-value-field' }, [ node, descr ? E('div', { 'class': 'cbi-value-description' }, descr) : E([]) ])
		]);
	},

	dash: function(v, unit) {
		return (v == null || v === '') ? '—' : (unit ? '%s %s'.format(v, unit) : String(v));
	},

	table: function(rows) {
		return E('table', { 'class': 'table' }, rows.filter(function(r) { return r; }).map(function(r) {
			return E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td left', 'style': 'width:33%' }, r[0]),
				E('td', { 'class': 'td left', 'style': 'overflow-wrap:anywhere' }, r[1])
			]);
		}));
	},

	// Wide tables scroll in their own box on a phone, not the whole page
	wide: function(rows) {
		return E('div', { 'style': 'overflow-x:auto' }, E('table', { 'class': 'table' }, rows));
	},

	header: function(cells) {
		return E('tr', { 'class': 'tr table-titles' }, cells.map(function(c) { return E('th', { 'class': 'th left' }, c); }));
	},

	dataRow: function(titles, cells) {
		return E('tr', { 'class': 'tr' }, cells.map(function(c, i) {
			return E('td', { 'class': 'td left', 'data-title': titles[i] }, c);
		}));
	},

	section: function(title, body) {
		return E('div', { 'class': 'cbi-section' }, [ E('h3', {}, title), body ]);
	},

	// "lte-…" style names from ModemManager to what people call them
	band: function(b) {
		var m = String(b).match(/^(utran|eutran|ngran)-(\d+)$/);
		return m ? { utran: 'U', eutran: 'B', ngran: 'n' }[m[1]] + m[2] : b;
	},

	// Where an LTE cell is, or null when the modem does not tell
	tower: function(cell) {
		if (!cell || (cell.type && cell.type != 'lte') || !/^[0-9A-Fa-f]+$/.test(cell.ci || ''))
			return null;
		var n = parseInt(cell.ci, 16), op = /^\d{5,6}$/.test(cell.operator_id || '') ? cell.operator_id : null;
		return {
			// an LTE cell ID is the tower number and 8 bits for the sector
			enb: n >> 8,
			sector: n & 255,
			// microseconds for the way there and back: 150 m each
			km: cell.timing_advance == null ? null : Math.round(cell.timing_advance * 15) / 100,
			map: op ? 'https://www.cellmapper.net/map?MCC=%s&MNC=%d&type=LTE'.format(op.slice(0, 3), parseInt(op.slice(3), 10)) : null
		};
	},

	// The LTE cell in use
	servingCell: function(m) {
		return (m.cells || []).filter(function(c) { return c.serving && c.type == 'lte'; })[0] || null;
	},

	tech: function(t) {
		return { 'lte': 'LTE', '5gnr': '5G NR', 'umts': 'UMTS', 'hsdpa': 'HSDPA', 'hsupa': 'HSUPA', 'hspa': 'HSPA', 'hspa-plus': 'HSPA+', 'gsm': 'GSM', 'gprs': 'GPRS', 'edge': 'EDGE' }[t] || t;
	},

	modeName: function(m) {
		if (!m)
			return '—';
		var names = m.allowed.map(function(x) { return x.toUpperCase(); }).join(' + ');
		if (m.allowed.length == 1)
			return _('%s only').format(names);
		return m.preferred ? _('%s, prefer %s').format(names, m.preferred.toUpperCase()) : names;
	},

	// "2026-03-12T16:53:12+07" is not valid for Date() without the minutes
	date: function(s) {
		if (!s)
			return null;
		var d = new Date(String(s).replace(/([+-]\d\d)$/, '$1:00'));
		return isNaN(d.getTime()) ? null : d;
	}
});

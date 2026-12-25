'use strict';
'require view';
'require poll';
'require cellular.common as cellular';

// text-safe replacement, see cellular/common.js
var E = cellular.E;

return view.extend({
	handleSave: null,
	handleSaveApply: null,
	handleReset: null,

	load: function() {
		return cellular.status(true);
	},

	act: function(m, op, args, title) {
		var self = this;
		return cellular.run(cellular.api.call(m.id, op, args.id, args.number, args.tones), title, null, op == 'hangup' || op == 'dtmf')
			.catch(function() {}).then(function() { return cellular.status(true).then(function(st) { self.st = st; self.draw(); }); });
	},

	renderCalls: function(m) {
		var self = this, calls = (m.calls || []).slice().sort(function(a, b) { return b.id - a.id; });
		if (!calls.length)
			return E('p', {}, _('No calls.'));
		var titles = [ _('Number'), _('Direction'), _('State'), '' ];
		return cellular.wide([
			E('tr', { 'class': 'tr table-titles' }, titles.map(function(t) { return E('th', { 'class': 'th left' }, t); }))
		].concat(calls.map(function(c) {
			var buttons = [];
			if (c.state == 'ringing-in' || c.state == 'waiting')
				buttons.push(cellular.button(_('Answer'), 'cbi-button-positive', function() { self.act(m, 'answer', { id: c.id }, _('Answering')); }), ' ');
			if (c.state != 'terminated')
				buttons.push(cellular.button(_('Hang up'), 'cbi-button-negative', function() { self.act(m, 'hangup', { id: c.id }, _('Hanging up')); }));
			return E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td left', 'data-title': titles[0] }, cellular.dash(c.number)),
				E('td', { 'class': 'td left', 'data-title': titles[1] }, c.direction == 'incoming' ? _('incoming') : c.direction == 'outgoing' ? _('outgoing') : '—'),
				E('td', { 'class': 'td left', 'data-title': titles[2] }, cellular.dash(c.state) + (c.reason && c.reason != 'unknown' ? ' (' + c.reason + ')' : '')),
				E('td', { 'class': 'td right' }, buttons)
			]);
		})));
	},

	renderDialer: function() {
		var self = this;
		this.number = E('input', { 'type': 'tel', 'class': 'cbi-input-text', 'maxlength': 16, 'placeholder': '+62…' });
		this.tones = E('input', { 'type': 'text', 'class': 'cbi-input-text', 'maxlength': 32, 'placeholder': '1234#' });
		this.keypad = cellular.field(_('Tones (DTMF)'), E('div', {}, [ this.tones, ' ', cellular.button(_('Send tones'), 'cbi-button-action', function() {
			var m = cellular.pick(self.st), c = m && (m.calls || []).filter(function(x) { return x.state == 'active'; })[0];
			if (c)
				self.act(m, 'dtmf', { id: c.id, tones: self.tones.value.trim().toUpperCase() }, _('Sending tones'));
		}) ]));
		return cellular.section(_('New call'), [
			cellular.field(_('Number'), E('div', {}, [ this.number, ' ', cellular.button(_('Call'), 'cbi-button-positive', function() {
				var m = cellular.pick(self.st);
				if (m)
					self.act(m, 'dial', { number: self.number.value.replace(/[ ()-]/g, '') }, _('Calling'));
			}) ])),
			this.keypad
		]);
	},

	draw: function() {
		var m = cellular.pick(this.st), msg = null;
		if (!this.st.error && this.st.calls_enabled === false)
			msg = E('p', {}, [ _('SIM calls are turned off.'), ' ', E('a', { 'href': L.url('admin/network/cellular/advanced') }, _('Turn them on in Advanced')) ]);
		else if (!m)
			msg = cellular.noModem(this.st);
		else if (!m.caps.voice)
			msg = E('p', {}, _('This modem does not support voice calls'));

		this.dialer.style.display = msg ? 'none' : '';
		if (msg) {
			cellular.content(this.body, msg);
			return;
		}
		this.keypad.style.display = (m.calls || []).some(function(c) { return c.state == 'active'; }) ? '' : 'none';
		cellular.content(this.body, [
			m.caps.audio ? E([]) : E('div', { 'class': 'alert-message warning' },
				_('This modem has no USB audio interface. Calls can be placed and ended, but you will not hear anything.')),
			cellular.section(_('Calls'), this.renderCalls(m))
		]);
	},

	render: function(st) {
		var self = this;
		this.st = st;
		this.body = E('div');
		this.dialer = E('div', {}, this.renderDialer());
		this.draw();
		poll.add(function() { return cellular.status(true).then(function(s) { self.st = s; self.draw(); }); }, 3);
		return E([], [
			E('h2', {}, _('Calls')),
			cellular.modemSelect(st, function() { self.draw(); }),
			this.body,
			this.dialer
		]);
	}
});

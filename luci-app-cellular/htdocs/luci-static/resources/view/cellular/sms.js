'use strict';
'require view';
'require ui';
'require cellular.common as cellular';

// text-safe replacement, see cellular/common.js
var E = cellular.E;

var GSM7 = /^[@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !"#¤%&'()*+,\-./0-9:;<=>?¡A-ZÄÖÑÜ§¿a-zäöñüà^{}\\[~\]|€]*$/;

function parts(text) {
	if (GSM7.test(text)) {
		var n = text.length + (text.match(/[\^{}\\[~\]|€]/g) || []).length;
		return n <= 160 ? 1 : Math.ceil(n / 153);
	}
	return text.length <= 70 ? 1 : Math.ceil(text.length / 67);
}

return view.extend({
	handleSave: null,
	handleSaveApply: null,
	handleReset: null,

	load: function() {
		var self = this;
		return cellular.status(false).then(function(st) { return self.fetch(st); });
	},

	fetch: function(st) {
		var m = cellular.pick(st);
		this.fetched = cellular.stamp(st);
		return m ? L.resolveDefault(cellular.api.sms_list(m.id), {}).then(function(r) { return [ st, m, r.messages || [] ]; }) : [ st, null, [] ];
	},

	threads: function(messages) {
		var by = {};
		messages.forEach(function(s) {
			var k = s.number || _('unknown');
			(by[k] = by[k] || []).push(s);
		});
		var time = function(s) { var d = cellular.date(s.time); return d ? d.getTime() : 0; };
		return Object.keys(by).map(function(k) {
			by[k].sort(function(a, b) { return time(a) - time(b) || a.id - b.id; });
			return { number: k, messages: by[k], last: time(by[k][by[k].length - 1]) };
		}).sort(function(a, b) { return b.last - a.last; });
	},

	remove: function(m, ids, text) {
		var self = this;
		cellular.confirm(_('Delete messages'), text, _('Delete'), function() {
			cellular.run(cellular.api.sms_delete(m.id, ids), _('Deleting messages')).catch(function() {}).then(function() { return self.refresh(true); });
		});
	},

	renderThreads: function(m, messages) {
		var self = this, list = this.threads(messages);
		if (!list.length)
			return E('p', {}, _('No messages on the modem or SIM card.'));
		if (!list.some(function(t) { return t.number == self.open; }))
			this.open = list[0].number;

		var names = E('div', { 'style': 'flex:1 1 12em;min-width:0' }, list.map(function(t) {
			var sel = t.number == self.open;
			return E('button', {
				'class': 'btn cbi-button' + (sel ? ' cbi-button-action' : ''),
				'style': 'display:block;width:100%;margin:0 0 .3em;text-align:left;overflow:hidden;text-overflow:ellipsis',
				'aria-pressed': sel ? 'true' : 'false',
				'click': function() { self.open = t.number; self.draw(); }
			}, '%s (%d)'.format(t.number, t.messages.length));
		}));

		var cur = list.filter(function(t) { return t.number == self.open; })[0];
		var bubbles = cur.messages.map(function(s) {
			var d = cellular.date(s.time);
			return E('div', { 'style': 'margin:.5em 0;display:flex;justify-content:' + (s.incoming ? 'flex-start' : 'flex-end') },
				E('div', { 'style': 'max-width:85%;border:1px solid;border-color:rgba(128,128,128,.5);border-radius:8px;padding:.5em .8em' }, [
					E('div', { 'style': 'white-space:pre-wrap;overflow-wrap:anywhere' }, s.text == null ? _('(no text)') : s.text),
					E('small', { 'style': 'opacity:.75' }, [
						(d ? d.toLocaleString() : _('no time')) + ' · ' + cellular.dash(s.state) + ' · ' + cellular.dash(s.storage) + ' ',
						E('a', { 'href': '#', 'click': function(ev) {
							ev.preventDefault();
							if (!cellular.readonly())
								self.remove(m, [ s.id ], _('Delete this message?'));
						} }, _('Delete'))
					])
				]));
		});

		return E('div', { 'style': 'display:flex;flex-wrap:wrap;gap:1em' }, [
			names,
			E('div', { 'style': 'flex:3 1 18em;min-width:0' }, [
				E('div', { 'style': 'display:flex;justify-content:space-between;flex-wrap:wrap;gap:.5em' }, [
					E('strong', {}, cur.number),
					E('span', {}, [
						/^\+?[0-9]{3,15}$/.test(cur.number) ? cellular.button(_('Reply'), 'cbi-button-action', function() {
							self.number.value = cur.number;
							self.text.focus();
						}) : E([]), ' ',
						cellular.button(_('Delete all'), 'cbi-button-negative', function() {
							self.remove(m, cur.messages.map(function(s) { return s.id; }), _('Delete all %d messages of %s?').format(cur.messages.length, cur.number));
						})
					])
				]),
				E('div', {}, bubbles)
			])
		]);
	},

	renderComposer: function() {
		var self = this, count = E('span', {}, '0');
		this.number = E('input', { 'type': 'tel', 'class': 'cbi-input-text', 'maxlength': 16, 'placeholder': '+62…' });
		this.text = E('textarea', { 'class': 'cbi-input-textarea', 'rows': 3, 'maxlength': 1000, 'style': 'width:100%;max-width:40em', 'input': function(ev) {
			var t = ev.target.value;
			cellular.content(count, t.length ? _('%d characters, %d SMS').format(t.length, parts(t)) : '0');
		} });
		return cellular.section(_('New message'), [
			cellular.field(_('Number'), this.number),
			cellular.field(_('Text'), this.text, count),
			E('div', { 'class': 'right' }, cellular.button(_('Send'), 'cbi-button-apply', function() {
				var m = cellular.pick(self.st), number = self.number.value.replace(/[ ()-]/g, '');
				if (!m)
					return;
				cellular.run(cellular.api.sms_send(m.id, number, self.text.value), _('Sending message')).then(function() {
					ui.addTimeLimitedNotification(_('Message sent'), E('p', {}, _('Sent to %s.').format(number)), 5000, 'info');
					self.text.value = '';
					cellular.content(count, '0');
					self.open = number;
				}).catch(function() {}).then(function() { return self.refresh(true); });
			}))
		]);
	},

	renderUssd: function() {
		var self = this, code = E('input', { 'type': 'text', 'class': 'cbi-input-text', 'maxlength': 160, 'placeholder': '*123#' });
		var out = E('pre', { 'style': 'white-space:pre-wrap;display:none' }), active = false;
		var send = cellular.button(_('Send'), 'cbi-button-action', function() { go(active ? 'respond' : 'start'); });
		var cancel = cellular.button(_('End session'), 'cbi-button-neutral', function() { go('cancel'); });
		cancel.style.display = 'none';
		var go = function(op) {
			var m = cellular.pick(self.st);
			if (!m)
				return;
			cellular.run(cellular.api.ussd(m.id, op, code.value.trim()), _('Asking the network')).then(function(r) {
				active = op != 'cancel' && r.status == 'user-response';
				out.style.display = op == 'cancel' ? 'none' : '';
				cellular.content(out, r.reply || _('(empty reply)'));
				code.value = '';
			}).catch(function() { active = false; }).then(function() {
				cancel.style.display = active ? '' : 'none';
			});
		};
		return cellular.section(_('USSD codes'), [
			E('p', { 'class': 'cbi-section-descr' }, _('Balance checks and operator menus. When the network asks a question, type the answer in the same field.')),
			cellular.field(_('Code'), E('div', {}, [ code, ' ', send, ' ', cancel ])),
			out
		]);
	},

	draw: function() {
		var m = cellular.pick(this.st);
		if (!m)
			cellular.content(this.list, cellular.noModem(this.st));
		else if (!m.caps.sms)
			cellular.content(this.list, E('p', {}, _('This modem does not support SMS.')));
		else
			cellular.content(this.list, this.renderThreads(m, this.messages));
		this.compose.style.display = m && m.caps.sms ? '' : 'none';
		this.ussd.style.display = m && m.caps.ussd ? '' : 'none';
	},

	// force: also when the service has not read the modem since the last time
	refresh: function(force) {
		var self = this;
		return cellular.status(false).then(function(st) {
			return force || cellular.stamp(st) != self.fetched ? self.fetch(st) : null;
		}).then(function(d) {
			if (!d)
				return;
			var key = JSON.stringify([ d[2], d[1] && d[1].id, d[1] && d[1].caps, d[0].error ]);
			self.st = d[0];
			self.messages = d[2];
			// redraw only on change, so that scrolling and focus stay put
			if (key != self.key) {
				self.key = key;
				self.draw();
			}
		});
	},

	render: function(d) {
		var self = this;
		this.st = d[0];
		this.messages = d[2];
		this.list = E('div');
		this.compose = E('div', {}, this.renderComposer());
		this.ussd = E('div', {}, this.renderUssd());
		this.draw();
		cellular.poll(function() { return self.refresh(); }, 5);
		return E([], [
			E('h2', {}, _('SMS')),
			cellular.modemSelect(this.st, function() { self.open = null; self.key = null; self.refresh(true); }),
			cellular.section(_('Messages'), this.list),
			this.compose,
			this.ussd
		]);
	}
});

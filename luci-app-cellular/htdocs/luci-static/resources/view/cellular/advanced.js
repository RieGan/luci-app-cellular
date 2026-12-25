'use strict';
'require view';
'require form';
'require uci';
'require cellular.common as cellular';

// text-safe replacement, see cellular/common.js
var E = cellular.E;

return view.extend({
	load: function() {
		return Promise.all([ cellular.status(false), uci.load('cellular') ]);
	},

	renderConsole: function(st) {
		var m = cellular.pick(st);
		if (!m)
			return cellular.noModem(st);
		if (!m.caps.at)
			return E('p', {}, m.at_supported ?
				(st.at_bind ? _('The AT port is not ready yet. This takes up to a minute after turning it on.') : _('Turn on "AT port" above to use AT commands on this modem.')) :
				_('AT commands are only available on the Foxconn T99W175 / Dell DW5930e connected over USB.'));

		var cmd = E('input', { 'type': 'text', 'class': 'cbi-input-text', 'maxlength': 202, 'placeholder': 'ATI', 'style': 'font-family:monospace', 'spellcheck': 'false' });
		var out = E('pre', { 'style': 'white-space:pre-wrap;overflow-wrap:anywhere;max-height:30em;overflow:auto' }, _('Replies appear here.'));
		var send = function() {
			var text = cmd.value.trim();
			cellular.run(cellular.api.at_command(m.id, text), _('AT command')).then(function(r) {
				cellular.content(out, '> ' + text + '\n' + (r.reply || _('(no text; the modem may have replied ERROR)')));
			}).catch(function() {});
		};
		cmd.addEventListener('keydown', function(ev) {
			if (ev.key == 'Enter') {
				ev.preventDefault();
				send();
			}
		});
		return E('div', {}, [
			E('div', { 'class': 'alert-message warning' }, _('AT commands go to the modem unchecked. A wrong one can disable it.')),
			cellular.field(_('Command'), E('div', {}, [ cmd, ' ', cellular.button(_('Send'), 'cbi-button-action', send) ])),
			out
		]);
	},

	render: function(data) {
		var self = this, m = new form.Map('cellular', _('Advanced'));
		var s = m.section(form.NamedSection, 'main', 'cellular', _('Settings')), o;
		s.addremove = false;

		o = s.option(form.Flag, 'enabled', _('Enable'), _('Without the service the Cellular pages show nothing.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'interval', _('Poll interval'), _('Seconds between readings, 5–60.'));
		o.datatype = 'range(5,60)';
		o.placeholder = '10';

		o = s.option(form.Value, 'rollback', _('Rollback time'), _('Seconds to wait for the connection after a change before the previous settings return, 30–300.'));
		o.datatype = 'range(30,300)';
		o.placeholder = '90';

		o = s.option(form.ListValue, 'calls', _('SIM calls'));
		o.value('auto', _('On when the modem supports them'));
		o.value('off', _('Off'));
		o.default = 'auto';

		o = s.option(form.Flag, 'sms_log', _('Log new SMS'), _('Writes the sender of each new message to the system log, never the text.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Flag, 'at_bind', _('AT port'), _('Foxconn T99W175 / Dell DW5930e over USB only: enables AT commands and the modem temperature. ModemManager restarts once, which interrupts mobile data.'));
		o.default = '0';
		o.rmempty = false;

		return m.render().then(function(node) {
			return E([], [ node, cellular.section(_('AT console'), self.renderConsole(data[0])) ]);
		});
	}
});

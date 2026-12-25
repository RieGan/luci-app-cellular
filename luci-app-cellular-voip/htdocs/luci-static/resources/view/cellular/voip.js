'use strict';
'require view';
'require form';
'require poll';
'require rpc';
'require uci';
'require tools.widgets as widgets';
'require cellular.common as cellular';

// text-safe replacement, see cellular/common.js
var E = cellular.E;

var callStatus = rpc.declare({ object: 'cellular_voip', method: 'status', expect: { '': {} } });

function password() {
	var set = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789', b = new Uint8Array(20);
	window.crypto.getRandomValues(b);
	return Array.from(b, function(x) { return set[x % set.length]; }).join('');
}

function plain(section_id, v) {
	return /[;\[\]\x00-\x1f]/.test(v || '') ? _('The characters ; [ ] are not allowed') : true;
}

return view.extend({
	load: function() {
		return Promise.all([ L.resolveDefault(callStatus(), {}), uci.load('cellular_voip') ]);
	},

	renderStatus: function(st) {
		var color = st.registration == 'Registered' ? cellular.COLOR_OK : cellular.COLOR_BAD;
		var online = st.online || {}, numbers = Object.keys(online);
		return E('div', {}, [
			st.error ? E('div', { 'class': 'alert-message warning' }, _('The last change was not applied: %s').format(st.error)) : E([]),
			cellular.table([
				[ _('SIP server'), !st.enabled ? _('turned off') : st.running ? E('strong', { 'style': 'color:' + cellular.COLOR_OK }, _('running')) : E('strong', { 'style': 'color:' + cellular.COLOR_BAD }, _('not running')) ],
				st.running && st.trunk ? [ _('Provider'), E('strong', { 'style': 'color:' + color }, cellular.dash(st.registration)) ] : null,
				st.running ? [ _('Phones online'), numbers.length ? numbers.map(function(n) {
					return n + ' (' + online[n].map(function(c) { return c.address + (c.reachable ? '' : ', ' + _('not reachable')); }).join('; ') + ')';
				}).join(', ') : _('none') ] : null,
				[ _('Server address for phones'), st.addresses && st.addresses.length ? E('code', {}, st.addresses.map(function(a) { return a + ':5060 (UDP)'; }).join(', ')) : '—' ]
			])
		]);
	},

	render: function(data) {
		var self = this, m = new form.Map('cellular_voip', _('SIP phones'),
			_('Phones on your LAN call each other, and the outside world through a SIP provider over the mobile data connection. SIM calls are not connected to these phones, because the modem has no audio path.'));
		var s, o;

		s = m.section(form.NamedSection, 'main', 'voip', _('Server'));
		s.addremove = false;
		o = s.option(form.Flag, 'enabled', _('Enable'));
		o.default = '0';
		o.rmempty = false;
		o = s.option(widgets.NetworkSelect, 'lan', _('Phone networks'), _('Phones may only register from these networks.'));
		o.multiple = true;
		o.nocreate = true;
		o.default = 'lan';

		s = m.section(form.NamedSection, 'trunk', 'trunk', _('SIP provider'), _('Leave the address empty to use only internal calls.'));
		s.addremove = false;
		o = s.option(form.Value, 'server', _('Address'));
		o.datatype = 'or(hostname, ip4addr("nomask"))';
		o.placeholder = 'sip.example.com';
		o = s.option(form.Value, 'port', _('Port'));
		o.datatype = 'port';
		o.placeholder = '5060';
		o = s.option(form.ListValue, 'transport', _('Transport'));
		o.value('udp', 'UDP');
		o.value('tcp', 'TCP');
		o.default = 'udp';
		o = s.option(form.Value, 'username', _('Username'));
		o.validate = function(id, v) { return !v || /^[A-Za-z0-9._+-]{1,64}$/.test(v) ? true : _('Only letters, digits and . _ + -'); };
		o = s.option(form.Value, 'password', _('Password'));
		o.password = true;
		o.validate = plain;
		o = s.option(form.Value, 'caller_id', _('Caller ID'), _('Optional number to show on outgoing calls, if the provider allows it.'));
		o.validate = function(id, v) { return !v || /^[A-Za-z0-9._+-]{1,40}$/.test(v) ? true : _('Only letters, digits and . _ + -'); };

		s = m.section(form.GridSection, 'extension', _('Phones'), _('Each phone or softphone gets a number and a password. The number is also its username.'));
		s.anonymous = true;
		s.addremove = true;
		s.nodescriptions = true;
		s.addbtntitle = _('Add phone');
		s.handleAdd = function(ev) {
			var id = uci.add('cellular_voip', 'extension'), used = uci.sections('cellular_voip', 'extension').map(function(x) { return x.number; }), n = 101;
			while (used.indexOf(String(n)) >= 0)
				n++;
			uci.set('cellular_voip', id, 'number', String(n));
			uci.set('cellular_voip', id, 'password', password());
			m.addedSection = id;
			return this.renderMoreOptionsModal(id);
		};
		o = s.option(form.Value, 'number', _('Number'));
		o.rmempty = false;
		o.validate = function(id, v) {
			if (!/^[0-9]{2,6}$/.test(v || ''))
				return _('2 to 6 digits');
			return uci.sections('cellular_voip', 'extension').some(function(x) { return x['.name'] != id && x.number == v; }) ? _('This number is already used') : true;
		};
		o = s.option(form.Value, 'name', _('Name'));
		o.validate = function(id, v) { return /["<>\\;\[\]]/.test(v || '') || (v || '').length > 40 ? _('Up to 40 characters, without " < > \\ ; [ ]') : true; };
		o = s.option(form.Value, 'password', _('Password'), _('Generated; copy it into the phone.'));
		o.rmempty = false;
		o.password = true;
		o.modalonly = true;
		o.validate = function(id, v) { return (v || '').length < 12 ? _('At least 12 characters') : plain(id, v); };

		var box = E('div', {}, this.renderStatus(data[0]));
		poll.add(function() {
			return L.resolveDefault(callStatus(), {}).then(function(st) { cellular.content(box, self.renderStatus(st)); });
		}, 5);

		return m.render().then(function(node) {
			node.insertBefore(cellular.section(_('Status'), box), node.querySelector('.cbi-section'));
			return node;
		});
	}
});

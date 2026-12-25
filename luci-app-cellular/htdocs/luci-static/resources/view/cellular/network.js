'use strict';
'require view';
'require ui';
'require cellular.common as cellular';

// text-safe replacement, see cellular/common.js
var E = cellular.E;

function select(value, options) {
	return E('select', { 'class': 'cbi-input-select' }, options.map(function(o) {
		return E('option', { 'value': o[0], 'selected': o[0] == value ? '' : null }, o[1]);
	}));
}

function input(value, attrs) {
	return E('input', Object.assign({ 'type': 'text', 'class': 'cbi-input-text', 'value': value || '', 'autocomplete': 'off' }, attrs || {}));
}

function actions(nodes) {
	return E('div', { 'class': 'right', 'style': 'margin-top:.5em' }, nodes);
}

return view.extend({
	handleSave: null,
	handleSaveApply: null,
	handleReset: null,

	load: function() {
		return cellular.status(false);
	},

	refresh: function() {
		var self = this;
		return cellular.status(false).then(function(st) { self.draw(st); });
	},

	change: function(promise, title) {
		var note = _('Mobile data stops for a moment. If the connection is not back within %d seconds, the previous settings return by themselves.').format(this.st.rollback || 90);
		var self = this;
		return cellular.run(promise, title, note).then(function() {
			ui.addTimeLimitedNotification(title, E('p', {}, _('Done. The connection is up.')), 5000, 'info');
		}).catch(function() {}).then(function() { return self.refresh(); });
	},

	renderMode: function(m) {
		var self = this, current = m.network.allowedmode ? m.network.allowedmode + '/' + (m.network.preferredmode || 'none') : 'any/none';
		var options = [ [ 'any/none', _('Automatic (all technologies)') ] ];
		m.supported_modes.forEach(function(x) {
			// netifd needs a preferred technology when several are allowed
			if (x.allowed.length == 1 || x.preferred)
				options.push([ x.allowed.join('|') + '/' + (x.preferred || 'none'), cellular.modeName(x) ]);
		});
		var sel = select(current, options);
		return cellular.section(_('Network mode'), [
			cellular.field(_('Mode'), sel, _('In use now: %s').format(cellular.modeName(m.current_mode))),
			actions(cellular.button(_('Apply mode'), 'cbi-button-apply', function() {
				var v = sel.value.split('/');
				self.change(cellular.api.set_mode(m.id, v[0], v[1]), _('Changing network mode'));
			}))
		]);
	},

	renderBands: function(m) {
		var self = this, boxes = [];
		var groups = [ [ '3G', 'utran-' ], [ '4G', 'eutran-' ], [ '5G', 'ngran-' ] ];
		var known = function(b) { return groups.some(function(g) { return b.indexOf(g[1]) == 0; }); };
		var nodes = groups.map(function(g) {
			var list = m.supported_bands.filter(function(b) { return b.indexOf(g[1]) == 0; });
			return list.length ? [ g[0], list ] : null;
		});
		var other = m.supported_bands.filter(function(b) { return !known(b); });
		if (other.length)
			nodes.push([ _('Other'), other ]);

		var fields = nodes.filter(function(x) { return x; }).map(function(g) {
			var own = g[1].slice().sort(function(a, b) {
				return (parseInt(a.replace(/^\D+/, '')) || 0) - (parseInt(b.replace(/^\D+/, '')) || 0);
			}).map(function(b) {
				var c = E('input', { 'type': 'checkbox', 'value': b, 'checked': m.current_bands.indexOf(b) >= 0 ? '' : null });
				boxes.push(c);
				return [ c, E('label', { 'style': 'display:inline-block;min-width:4.5em;margin:.15em .4em .15em 0' }, [ c, ' ', cellular.band(b) ]) ];
			});
			var set = function(on) {
				return function(ev) {
					ev.preventDefault();
					own.forEach(function(o) { o[0].checked = on; });
				};
			};
			return cellular.field(g[0], E('div', {}, [
				E('div', {}, own.map(function(o) { return o[1]; })),
				E('small', {}, [ E('a', { 'href': '#', 'click': set(true) }, _('all')), ' · ', E('a', { 'href': '#', 'click': set(false) }, _('none')) ])
			]));
		});

		return cellular.section(_('Bands'), [
			E('p', { 'class': 'cbi-section-descr' }, _('The modem only uses the bands selected here. The choice is stored in the modem itself.')),
			E('div', {}, fields),
			actions([
				cellular.button(_('Allow all bands'), 'cbi-button-neutral', function() {
					self.change(cellular.api.set_bands(m.id, [ 'any' ]), _('Changing bands'));
				}), ' ',
				cellular.button(_('Apply bands'), 'cbi-button-apply', function() {
					var list = boxes.filter(function(c) { return c.checked; }).map(function(c) { return c.value; });
					self.change(cellular.api.set_bands(m.id, list), _('Changing bands'));
				})
			])
		]);
	},

	renderOperator: function(m) {
		var self = this, results = E('div'), code = input(m.network.plmn, { 'placeholder': _('automatic'), 'maxlength': 6, 'inputmode': 'numeric' });
		var apply = function(plmn) {
			self.change(cellular.api.set_operator(m.id, plmn), _('Changing operator'));
		};
		return cellular.section(_('Operator'), [
			cellular.field(_('Operator code'), code, _('Country and network code, for example 51089. Empty means automatic.')),
			results,
			actions([
				cellular.button(_('Scan networks'), 'cbi-button-action', function() {
					cellular.run(cellular.api.scan(m.id), _('Scanning networks'), _('This takes up to 5 minutes. Mobile data may pause.')).then(function(r) {
						var titles = [ _('Operator'), _('Code'), _('Technology'), _('Status'), '' ];
						cellular.content(results, !r.networks.length ? E('p', {}, _('No networks found.')) : cellular.wide([
							E('tr', { 'class': 'tr table-titles' }, titles.map(function(t) { return E('th', { 'class': 'th left' }, t); }))
						].concat(r.networks.map(function(n) {
							return E('tr', { 'class': 'tr' }, [
								E('td', { 'class': 'td left', 'data-title': titles[0] }, cellular.dash(n.name)),
								E('td', { 'class': 'td left', 'data-title': titles[1] }, n.code),
								E('td', { 'class': 'td left', 'data-title': titles[2] }, (n.tech || '—').split(/, */).map(cellular.tech).join(', ')),
								E('td', { 'class': 'td left', 'data-title': titles[3] }, cellular.dash(n.availability)),
								E('td', { 'class': 'td' }, cellular.button(_('Use'), 'cbi-button-action', function() { apply(n.code); }))
							]);
						}))));
					}).catch(function() {});
				}), ' ',
				cellular.button(_('Apply operator'), 'cbi-button-apply', function() { apply(code.value.trim()); })
			])
		]);
	},

	renderApn: function(m) {
		var self = this, n = m.network;
		var apn = input(n.apn, { 'maxlength': 100 });
		var type = select(n.iptype, [ [ 'ipv4', 'IPv4' ], [ 'ipv6', 'IPv6' ], [ 'ipv4v6', 'IPv4 + IPv6' ] ]);
		var auth = select(n.auth, [ [ 'none', _('None') ], [ 'pap', 'PAP' ], [ 'chap', 'CHAP' ], [ 'mschapv2', 'MSCHAPv2' ] ]);
		var user = input(n.username, { 'maxlength': 100 });
		var pass = input('', { 'type': 'password', 'maxlength': 100, 'autocomplete': 'new-password', 'placeholder': n.has_password ? _('unchanged') : '' });
		var roam = E('input', { 'type': 'checkbox', 'checked': n.allow_roaming ? '' : null });
		return cellular.section(_('Mobile data profile'), [
			cellular.field(_('APN'), apn),
			cellular.field(_('IP type'), type),
			cellular.field(_('Authentication'), auth),
			cellular.field(_('Username'), user),
			cellular.field(_('Password'), pass),
			cellular.field(_('Allow roaming'), roam),
			E('p', {}, [ _('More options (routing metric, MTU, initial bearer) are on the '), E('a', { 'href': L.url('admin/network/network') }, _('interface page')), '.' ]),
			actions(cellular.button(_('Apply profile'), 'cbi-button-apply', function() {
				// without authentication an old password has no use, so remove it
				var pw = auth.value == 'none' ? '' : (pass.value !== '' ? pass.value : undefined);
				self.change(cellular.api.set_apn(m.id, apn.value.trim(), type.value, auth.value, auth.value == 'none' ? '' : user.value, pw, roam.checked), _('Changing mobile data profile'));
			}))
		]);
	},

	renderPower: function(m) {
		var self = this;
		var act = function(op, title, note) {
			return cellular.run(cellular.api.power(m.id, op), title, note).catch(function() {}).then(function() { return self.refresh(); });
		};
		return cellular.section(_('Power'), [
			cellular.field(_('Radio'), E('div', {}, [
				E('strong', {}, m.power_state == 'on' ? _('on') : cellular.dash(m.power_state)), ' ',
				m.power_state == 'on' ?
					cellular.button(_('Turn radio off'), 'cbi-button-negative', function() {
						cellular.confirm(_('Turn radio off'), _('Mobile data, SMS and calls stop until you turn the radio on again.'), _('Turn off'), function() { act('low', _('Turning radio off')); });
					}) :
					cellular.button(_('Turn radio on'), 'cbi-button-positive', function() { act('on', _('Turning radio on')); })
			])),
			cellular.field(_('Restart'), cellular.button(_('Restart modem'), 'cbi-button-reset', function() {
				cellular.confirm(_('Restart modem'), _('The modem restarts and mobile data stops for about a minute.'), _('Restart'), function() { act('reset', _('Restarting modem'), _('This takes up to 3 minutes.')); });
			}))
		]);
	},

	renderSim: function(m) {
		var self = this, left = m.unlock_retries['sim-pin'], pukLeft = m.unlock_retries['sim-puk'];
		var needPuk = m.unlock_required == 'sim-puk', needPin = m.unlock_required == 'sim-pin';
		var num = function(len) { return input('', { 'type': 'password', 'inputmode': 'numeric', 'maxlength': len, 'autocomplete': 'off' }); };
		var pin = num(8), newPin = num(8), puk = num(8);
		var act = function(op, extra) {
			var a = extra || {};
			cellular.run(cellular.api.sim(m.id, op, a.pin, a.new_pin, a.puk, a.slot), _('SIM card')).then(function() {
				ui.addTimeLimitedNotification(_('SIM card'), E('p', {}, _('Done.')), 5000, 'info');
			}).catch(function() {}).then(function() { return self.refresh(); });
		};
		var rows = [];

		if (m.sim_slots.length > 1)
			rows.push(cellular.field(_('SIM slot'), E('div', {}, m.sim_slots.map(function(s) {
				var active = s.slot == m.primary_slot;
				var text = _('Slot %d').format(s.slot) + (s.esim ? ' (eSIM)' : s.present ? '' : ' (' + _('empty') + ')') + (active ? ' ✓' : '');
				var b = cellular.button(text, active ? 'cbi-button-positive' : 'cbi-button-neutral', function() {
					// an eSIM needs a profile and often another APN
					if (m.esim_slot) {
						window.location = L.url('admin/network/cellular/esim');
						return;
					}
					cellular.confirm(_('Switch SIM slot'), _('The modem switches to slot %d and reconnects.').format(s.slot), _('Switch'), function() { act('slot', { slot: s.slot }); });
				});
				if (active)
					b.disabled = true;
				return E('span', {}, [ b, ' ' ]);
			}))));

		if (!m.sim_path)
			rows.push(E('p', {}, _('No SIM card in the active slot.')));
		else if (needPuk)
			rows.push(
				E('div', { 'class': 'alert-message warning' }, _('The SIM is blocked and needs its PUK. Tries left: %s.').format(cellular.dash(pukLeft))),
				cellular.field('PUK', puk), cellular.field(_('New PIN'), newPin),
				actions(cellular.button(_('Unblock'), 'cbi-button-apply', function() { act('puk', { puk: puk.value, pin: newPin.value }); })));
		else if (needPin)
			rows.push(
				cellular.field('PIN', pin, _('Tries left: %s').format(cellular.dash(left))),
				actions(cellular.button(_('Unlock'), 'cbi-button-apply', function() { act('pin', { pin: pin.value }); })));
		else
			rows.push(
				cellular.field(_('Current PIN'), pin, _('Tries left: %s').format(cellular.dash(left))),
				cellular.field(_('New PIN'), newPin, _('Only for "Change PIN".')),
				actions([
					cellular.button(_('Turn PIN lock on'), 'cbi-button-neutral', function() { act('enable_pin', { pin: pin.value }); }), ' ',
					cellular.button(_('Turn PIN lock off'), 'cbi-button-neutral', function() { act('disable_pin', { pin: pin.value }); }), ' ',
					cellular.button(_('Change PIN'), 'cbi-button-apply', function() { act('change_pin', { pin: pin.value, new_pin: newPin.value }); })
				]));
		return cellular.section(_('SIM card'), rows);
	},

	draw: function(st) {
		var self = this, m = cellular.pick(st);
		this.st = st;
		if (!m) {
			cellular.content(this.box, cellular.noModem(st));
			return;
		}
		cellular.content(this.box, [
			cellular.modemSelect(st, function() { self.draw(self.st); }),
			m.network ? E([], [ this.renderMode(m), this.renderBands(m), this.renderOperator(m), this.renderApn(m) ]) :
				E('div', { 'class': 'alert-message warning' }, [
					_('No interface is configured for this modem, so network settings are not available. Create one with protocol ModemManager in '),
					E('a', { 'href': L.url('admin/network/network') }, _('Network → Interfaces')), '.'
				]),
			this.renderPower(m),
			this.renderSim(m)
		]);
	},

	render: function(st) {
		this.box = E('div');
		this.draw(st);
		return E([], [ E('h2', {}, _('Cellular network settings')), this.box ]);
	}
});

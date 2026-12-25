'use strict';
'require view';
'require ui';
'require cellular.common as cellular';

// text-safe replacement, see cellular/common.js
var E = cellular.E;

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

	fetch: function() {
		return cellular.status(false).then(function(st) {
			var m = cellular.pick(st);
			return (m ? L.resolveDefault(cellular.api.esim_info(m.id), {}) : Promise.resolve({})).then(function(info) {
				return { st: st, info: info };
			});
		});
	},

	load: function() {
		return this.fetch();
	},

	refresh: function() {
		var self = this;
		return this.fetch().then(function(d) { self.draw(d); });
	},

	// Every chip operation goes through here
	act: function(title, op, a) {
		var self = this, m = this.modem, note = this.info.active ? null :
			_('Mobile data stops while the modem uses the eSIM slot and comes back by itself. Do not turn off the router.');
		a = a || {};
		return cellular.run(cellular.api.esim(m.id, op, a.iccid, a.name, a.code, a.confirmation, a.apn, a.slot), title, note).then(function(r) {
			if (r.warning)
				ui.addNotification(title, E('p', {}, _('Done, but the operator has not been informed yet: %s').format(r.warning)), 'warning');
			else
				ui.addTimeLimitedNotification(title, E('p', {}, _('Done.')), 5000, 'info');
			return true;
		}).catch(function() { return false; }).then(function(ok) {
			return self.refresh().then(function() { return ok; });
		});
	},

	// Asks for one value before an action
	ask: function(title, text, field, label, action) {
		ui.showModal(title, [
			E('p', {}, text),
			field,
			E('div', { 'class': 'right', 'style': 'margin-top:1em' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')), ' ',
				E('button', { 'class': 'btn cbi-button-positive', 'click': function() { ui.hideModal(); action(); } }, label)
			])
		]);
	},

	switchTo: function(title, name, a) {
		var self = this, apn = input(this.modem.network.apn, { 'maxlength': 100 });
		this.ask(title,
			_('The modem changes to %s and reconnects. If there is no connection within %d seconds, everything goes back to the SIM in use now.').format(name, this.st.rollback || 90),
			cellular.field(_('APN'), apn, _('The APN of the new operator.')),
			_('Switch'), function() { self.act(title, 'use', Object.assign({ apn: apn.value.trim() }, a)); });
	},

	renderChip: function(m, info) {
		var self = this, chip = info.chip, others = m.sim_slots.filter(function(s) { return s.slot != info.slot; });
		var rows = [
			[ _('Slot'), _('Slot %d').format(info.slot) ],
			[ _('In use'), info.active ? _('yes') : _('no, the modem uses slot %d').format(m.primary_slot) ]
		];
		if (chip)
			rows.push(
				[ 'EID', cellular.dash(chip.eid) ],
				[ _('Free memory'), chip.free == null ? '—' : '%1024.1mB'.format(chip.free) ],
				[ _('Last read'), new Date(chip.read_at * 1000).toLocaleString() ]);
		if (chip && chip.pending.length)
			rows.push([ _('Messages to operators'), [
				_('%d waiting').format(chip.pending.length), ' ',
				cellular.button(_('Send'), 'cbi-button-action', function() { self.act(_('Informing the operator'), 'send'); })
			] ]);

		return cellular.section(_('eSIM chip'), [
			cellular.table(rows),
			actions([
				info.active && m.network ? others.map(function(s) {
					return [ cellular.button(_('Use the SIM card in slot %d').format(s.slot), 'cbi-button-neutral', function() {
						self.switchTo(_('Change SIM'), _('the SIM card in slot %d').format(s.slot), { slot: s.slot });
					}), ' ' ];
				}) : null,
				info.installed ? cellular.button(chip ? _('Read again') : _('Read eSIM'), 'cbi-button-action', function() { self.act(_('Reading the eSIM'), 'read'); }) : null
			])
		]);
	},

	renderProfile: function(m, info, p) {
		var self = this, name = p.name || p.provider || p.iccid, inUse = p.enabled && info.active;
		var buttons = [];
		if (!inUse && m.network)
			buttons.push(cellular.button(_('Use'), 'cbi-button-positive', function() {
				self.switchTo(_('Use eSIM profile'), '"%s"'.format(name), { iccid: p.iccid });
			}));
		if (p.enabled)
			buttons.push(cellular.button(_('Turn off'), 'cbi-button-neutral', function() {
				cellular.confirm(_('Turn off profile'), inUse ? _('"%s" is in use now. Mobile data stops until you choose another SIM.').format(name) :
					_('Turn off "%s"? You can turn it on again later.').format(name), _('Turn off'), function() { self.act(_('Turning off the profile'), 'disable', { iccid: p.iccid }); });
			}));
		buttons.push(cellular.button(_('Rename'), 'cbi-button-neutral', function() {
			var field = input(p.name, { 'maxlength': 64 });
			self.ask(_('Rename profile'), _('Only you see this name.'), cellular.field(_('Name'), field), _('Rename'), function() {
				self.act(_('Renaming the profile'), 'rename', { iccid: p.iccid, name: field.value.trim() });
			});
		}));
		if (!p.enabled)
			buttons.push(cellular.button(_('Delete'), 'cbi-button-negative', function() {
				cellular.confirm(_('Delete profile'), _('Delete "%s" for good? Most activation codes work only once, so you may need a new one from the operator.').format(name),
					_('Delete'), function() { self.act(_('Deleting the profile'), 'delete', { iccid: p.iccid }); });
			}));

		return E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td left', 'data-title': _('Name') }, cellular.dash(p.name)),
			E('td', { 'class': 'td left', 'data-title': _('Operator') }, cellular.dash(p.provider)),
			E('td', { 'class': 'td left', 'data-title': 'ICCID' }, p.iccid),
			E('td', { 'class': 'td left', 'data-title': _('Status') }, inUse ? _('in use') : p.enabled ? _('on') : _('off')),
			E('td', { 'class': 'td' }, buttons.map(function(b) { return [ b, ' ' ]; }))
		]);
	},

	renderProfiles: function(m, info) {
		var self = this, chip = info.chip;
		return cellular.section(_('Profiles'),
			!chip ? E('p', {}, _('Not read yet. Press "Read eSIM": mobile data stops for about half a minute.')) :
			!chip.profiles.length ? E('p', {}, _('No profiles on this chip.')) :
			cellular.wide([
				E('tr', { 'class': 'tr table-titles' }, [ _('Name'), _('Operator'), 'ICCID', _('Status'), '' ].map(function(t) {
					return E('th', { 'class': 'th left' }, t);
				}))
			].concat(chip.profiles.map(function(p) { return self.renderProfile(m, info, p); }))));
	},

	renderAdd: function() {
		var self = this;
		var code = input(this.code, { 'placeholder': 'LPA:1$…$…', 'maxlength': 600, 'spellcheck': 'false' });
		var pin = input('', { 'maxlength': 64 });
		return cellular.section(_('Add a profile'), [
			cellular.field(_('Activation code'), code, _('From your operator. A QR code contains the same text: scan it with a phone camera and copy it.')),
			cellular.field(_('Confirmation code'), pin, _('Only if your operator gave you one.')),
			E('p', {}, _('The operator gets the IMEI of the modem and the number of the eSIM chip (EID), as with a phone. This takes a few minutes.')),
			actions(cellular.button(_('Download profile'), 'cbi-button-apply', function() {
				// keep the code in the field when it fails
				self.code = code.value.trim();
				self.act(_('Adding eSIM profile'), 'add', { code: self.code, confirmation: pin.value }).then(function(ok) {
					if (ok) {
						self.code = '';
						return self.refresh();
					}
				});
			}))
		]);
	},

	draw: function(d) {
		var self = this, st = d.st, info = d.info, m = cellular.pick(st);
		this.st = st;
		this.info = info;
		this.modem = m;
		if (!m) {
			cellular.content(this.box, cellular.noModem(st));
			return;
		}
		cellular.content(this.box, [
			cellular.modemSelect(st, function() { self.refresh(); }),
			!info.slot ? E('p', {}, _('This modem reports no eSIM chip.')) : [
				info.installed ? null : E('div', { 'class': 'alert-message warning' }, [
					_('Install the package "lpac" to manage eSIM profiles: '),
					E('a', { 'href': L.url('admin/system/package-manager') }, _('System → Software')), '.'
				]),
				this.renderChip(m, info),
				info.installed ? [ this.renderProfiles(m, info), this.renderAdd() ] : null
			]
		]);
	},

	render: function(d) {
		this.box = E('div');
		this.draw(d);
		return E([], [ E('h2', {}, 'eSIM'), this.box ]);
	}
});

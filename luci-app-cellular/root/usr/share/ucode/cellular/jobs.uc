// In-memory job table: slow work replies with an id at once and the UI polls it.
'use strict';

const KEEP = 20;

export function create() {
	let jobs = {}, order = [], next = 1;

	return {
		add: function(name) {
			let id = `${next++}`;
			jobs[id] = { state: 'running', name };
			push(order, id);
			// drop the oldest finished ones, never a running one
			for (let i = 0; length(order) > KEEP && i < length(order); ) {
				if (jobs[order[i]].state == 'running') {
					i++;
					continue;
				}
				delete jobs[order[i]];
				splice(order, i, 1);
			}
			return id;
		},

		progress: function(id, text) {
			if (jobs[id]?.state == 'running')
				jobs[id].progress = text;
		},

		finish: function(id, result) {
			let j = jobs[id];
			if (!j || j.state != 'running')
				return;
			delete j.progress;
			if (result?.error) {
				j.state = 'error';
				j.error = result.error;
			}
			else {
				j.state = 'done';
				j.result = result ?? {};
			}
		},

		get: function(id) {
			return jobs[id] ?? { state: 'error', error: 'unknown job' };
		},

		count: () => length(order)
	};
};

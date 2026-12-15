'use strict';
'require view';
'require fs';
'require dom';
'require poll';

const RUN = '/tmp/podkop-monitor/';
const PAGE = 48;
const date = t => t > 0 ? new Date(t * 1000).toLocaleString('ru-RU') : '—';
const ms = n => n === -2 ? 'Нет данных' : n < 0 ? 'Нет ответа' : n + ' мс';
const state = n => n === 1 ? 'Поднят' : n === 0 ? 'Выключен' : 'Нет данных';
const bad = r => [r.a, r.b, r.dns].includes(-1) || r.up === 0;

function samples(csv) {
	return csv.trim().split('\n').filter(line => /^\d+(,-?\d+){7},[\d.;=]*$/.test(line)).map(line => {
		const [ts, a, b, dns, up, last, rx, tx, list] = line.split(',');
		const peers = {};
		for (const pair of list.split(';')) {
			const [ip, time] = pair.split('=');
			if (/^\d+(\.\d+){3}$/.test(ip) && time) peers[ip] = +time;
		}
		return { ts:+ts, a:+a, b:+b, dns:+dns, up:+up, last:+last, rx:+rx, tx:+tx, peers };
	}).reverse();
}

function transfer(row, prev) {
	if (!prev || row.up !== 1 || prev.up !== 1 || row.ts - prev.ts > 390 ||
		row.rx < prev.rx || row.tx < prev.tx) return '—';
	const kb = n => Math.round(n / 1024).toLocaleString('ru-RU');
	return kb(row.rx - prev.rx) + ' / ' + kb(row.tx - prev.tx);
}

function downloads(csv) {
	return csv.trim().split('\n').filter(line => /^\d+,\d+,\d+,\d{3}$/.test(line)).reverse().map(line => {
		const [ts, attempt, rc, code] = line.split(',');
		const reason = { 6:'ошибка DNS', 7:'нет соединения', 28:'таймаут', 60:'ошибка сертификата' }[rc];
		return [date(+ts), attempt, 'HTTP ' + code, reason ? reason + ' (curl ' + rc + ')' : +rc ? 'curl ' + rc : 'curl 0'];
	});
}

function table(labels, rows) {
	return E('div', { style:'overflow-x:auto;max-height:30em' }, E('table', {
		style:'width:100%;white-space:nowrap;font-variant-numeric:tabular-nums'
	}, [
		E('thead', {}, E('tr', {}, labels.map(label => E('th', { style:'text-align:left;padding:.5em' }, label)))),
		E('tbody', {}, rows.map(row => E('tr', {}, row.map(cell => E('td', {
			style:'padding:.5em;border-top:1px solid #8884' +
				(['Нет ответа','Выключен'].includes(cell) ? ';color:#d97706;font-weight:bold' : '')
		}, cell)))))
	]));
}

return view.extend({
	load() {
		return Promise.all(['health.csv','download.csv'].map(file =>
			L.resolveDefault(fs.read_direct(RUN + file, 'text'), '')));
	},

	render(data) {
		this.page = 0;
		this.addr = '';
		this.errors = false;
		this.panel = E('div');
		this.draw(data);
		poll.add(() => this.load().then(next => this.draw(next)), 300);
		return this.panel;
	},

	draw(data) {
		const history = samples(data[0]);
		const dl = downloads(data[1]);
		const rows = history.map((r, i) => ({ r, delta:transfer(r, history[i+1]) }))
			.filter(({r}) => !this.errors || bad(r));
		const pages = Math.max(1, Math.ceil(rows.length / PAGE));
		this.page = Math.min(this.page, pages - 1);
		const move = n => { this.page = n; this.draw(data); };
		const button = (text, n) => E('button', {
			'class':'btn', type:'button', disabled:n < 0 || n >= pages ? 'disabled' : null,
			click:() => move(n)
		}, text);
		const ips = [...new Set(history.flatMap(r => Object.keys(r.peers)))].sort();
		if (!ips.includes(this.addr)) this.addr = '';
		const select = E('select', {
			'class':'cbi-input-select', change:e => { this.addr = e.target.value; move(0); }
		}, ['', ...ips].map(ip => E('option', {
			value:ip, selected:this.addr === ip ? 'selected' : null
		}, ip || 'Все устройства')));
		const first = history[0];
		const now = Math.floor(Date.now()/1000);
		const recent = history.filter(r => now - r.ts <= 86400);
		const loss = recent.filter(bad).length;
		const panel = [
			E('h2', {}, 'История связи'),
			E('p', {}, first ? 'Последний замер ' + date(first.ts) + ' · За 24 часа замеров с ошибками ' + loss + ' из ' + recent.length :
				'Замеров пока нет. Проверьте, включена ли история связи в настройках.'),
			E('p', {}, 'Раз в 5 минут роутер проверяет HTTPS через WAN по двум IP и DNS через локальный резолвер. Время указано в часовом поясе браузера.')
		];
		if (first && now - first.ts > 660)
			panel.push(E('div', { 'class':'alert-message warning' }, 'Данные устарели. Новых замеров нет более 11 минут.'));
		if (first) panel.push(
			E('div', { style:'display:flex;align-items:center;gap:.7em;flex-wrap:wrap;margin:1em 0' }, [
				E('label', {}, ['Рукопожатия ', select]),
				E('label', {}, [E('input', { type:'checkbox', checked:this.errors ? 'checked' : null,
					change:e => { this.errors = e.target.checked; move(0); } }), ' Только ошибки']),
				button('Новее', this.page-1), E('span', {}, (this.page+1) + ' / ' + pages), button('Старее', this.page+1)
			]),
			rows.length ? table(['Замер','1.1.1.1','8.8.8.8','DNS','wg0','Последнее рукопожатие','Вход / выход, КиБ'],
				rows.slice(this.page*PAGE, (this.page+1)*PAGE).map(({r,delta}) => [
					date(r.ts), ms(r.a), ms(r.b), ms(r.dns), state(r.up), date(this.addr ? r.peers[this.addr] : r.last), delta
				])) : E('p', {}, 'В истории нет замеров с ошибками.'),
			E('p', {}, 'Выбор устройства меняет столбец рукопожатий. Трафик суммируется по всем пирам между соседними замерами. Старое рукопожатие может означать простой. Состояние wg0 само по себе не подтверждает доступность UDP извне.')
		);
		panel.push(E('h3', {}, 'Загрузка подписки'),
			E('p', {}, 'Последние 60 попыток. HTTP 302 вместе с curl 28 означает таймаут после перенаправления. Успешная передача ещё не гарантирует, что список удалось разобрать.'),
			dl.length ? table(['Время','Попытка','Ответ','Передача'], dl) : E('p', {}, 'После установки ещё не было загрузок.'));
		dom.content(this.panel, panel);
	},

	handleSaveApply:null,
	handleSave:null,
	handleReset:null
});

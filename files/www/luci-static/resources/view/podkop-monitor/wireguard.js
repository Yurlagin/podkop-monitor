'use strict';
'require view';
'require fs';
'require ui';
'require dom';
'require poll';
'require uqr';

const WG = '/usr/libexec/podkop-monitor/wg.sh';

// wg.sh всегда отвечает JSON-строкой; ошибки разбора превращаем в понятное сообщение,
// чтобы страница не падала молча.
function call(args) {
	return fs.exec(WG, args).then(res => {
		const out = ((res && res.stdout) || '').trim();
		try {
			return JSON.parse(out);
		} catch (e) {
			const err = ((res && res.stderr) || out || 'скрипт не ответил').trim();
			return { ok: false, error: err };
		}
	}).catch(e => ({ ok: false, error: String((e && e.message) || e) }));
}

function bytes(n) {
	n = Number(n) || 0;
	if (n < 1024) return n + ' Б';
	if (n < 1024 * 1024) return (n / 1024).toFixed(1) + ' КБ';
	if (n < 1024 * 1024 * 1024) return (n / 1024 / 1024).toFixed(1) + ' МБ';
	return (n / 1024 / 1024 / 1024).toFixed(2) + ' ГБ';
}

function handshake(ts) {
	ts = Number(ts) || 0;
	if (!ts) return 'не подключался';
	const d = new Date(ts * 1000);
	const pad = x => (x < 10 ? '0' + x : x);
	const mins = Math.floor((Date.now() / 1000 - ts) / 60);
	const ago = mins < 1 ? 'только что' : (mins < 60 ? mins + ' мин назад' : (mins < 1440 ? Math.floor(mins / 60) + ' ч назад' : Math.floor(mins / 1440) + ' дн назад'));
	return `${pad(d.getDate())}.${pad(d.getMonth() + 1)} ${pad(d.getHours())}:${pad(d.getMinutes())} (${ago})`;
}

return view.extend({
	load() {
		return call(['list']);
	},

	render(info) {
		const self = this;

		this.nameInput = E('input', {
			'type': 'text',
			'class': 'cbi-input-text',
			'placeholder': 'например iPhone (можно пусто — имя придумается)',
			'style': 'min-width:280px'
		});

		this.createBtn = E('button', {
			'class': 'btn cbi-button cbi-button-apply',
			'click': ui.createHandlerFn(this, 'handleCreate')
		}, 'Создать пира и показать QR');

		this.tbody = E('tbody', {}, E('tr', {}, E('td', { 'colspan': 5 }, E('em', {}, 'Загрузка…'))));

		const head = E('tr', { 'class': 'tr table-titles' }, [
			E('th', { 'class': 'th' }, 'Имя'),
			E('th', { 'class': 'th' }, 'Адрес'),
			E('th', { 'class': 'th' }, 'Последнее подключение'),
			E('th', { 'class': 'th' }, 'Трафик (принято / отдано)'),
			E('th', { 'class': 'th' }, '')
		]);

		const out = E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, 'WireGuard — телефоны через роутер'),
			E('div', { 'class': 'cbi-map-descr' }, [
				'Подключение с мобильного интернета к домашнему роутеру: весь трафик телефона идёт через ',
				'podkop, поэтому работают те же обходы, что и дома. ',
				'QR-код и конфиг показываются один раз — второй раз их получить нельзя, только создать нового пира.'
			])
		]);

		if (!info || info.ok !== true) {
			out.appendChild(E('div', { 'class': 'alert-message warning' }, [
				E('h4', {}, 'WireGuard не готов'),
				E('p', {}, (info && info.error) || 'Скрипт управления недоступен.'),
				E('p', {}, 'Проверьте, что установлены kmod-wireguard и wireguard-tools, а интерфейс wg0 поднят.')
			]));
			return out;
		}

		out.appendChild(E('div', { 'class': 'cbi-section' }, [
			E('p', {}, [
				E('strong', {}, 'Сервер: '),
				`${info.endpoint}:${info.port}`,
				E('span', { 'style': 'color:#777' }, ` · подсеть ${info.subnet} · DNS ${info.dns} · MTU ${info.mtu}`)
			]),
			E('div', { 'style': 'display:flex;gap:.5em;flex-wrap:wrap;align-items:center' }, [
				this.nameInput,
				this.createBtn
			])
		]));

		out.appendChild(E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, 'Подключённые устройства'),
			E('table', { 'class': 'table' }, [E('thead', {}, head), this.tbody])
		]));

		this.renderRows(info);
		poll.add(() => self.refresh(), 20);

		return out;
	},

	renderRows(res) {
		if (!this.tbody)
			return;

		if (!res || res.ok !== true) {
			dom.content(this.tbody, E('tr', {}, E('td', { 'colspan': 5 },
				E('em', {}, (res && res.error) || 'не удалось получить список пиров'))));
			return;
		}

		const peers = res.peers || [];

		if (!peers.length) {
			dom.content(this.tbody, E('tr', {}, E('td', { 'colspan': 5 },
				E('em', {}, 'Пока ни одного пира — создайте первого кнопкой выше.'))));
			return;
		}

		dom.content(this.tbody, peers.map(p => E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td' }, p.name || '—'),
			E('td', { 'class': 'td' }, p.ip || '—'),
			E('td', { 'class': 'td' }, handshake(p.handshake)),
			E('td', { 'class': 'td' }, `${bytes(p.rx)} / ${bytes(p.tx)}`),
			E('td', { 'class': 'td' }, E('button', {
				'class': 'btn cbi-button cbi-button-remove',
				'click': ui.createHandlerFn(this, 'handleDelete', p)
			}, 'Удалить'))
		])));
	},

	refresh() {
		if (!this.tbody)
			return Promise.resolve();
		return call(['list']).then(res => this.renderRows(res));
	},

	handleCreate() {
		const name = (this.nameInput.value || '').trim();
		const btn = this.createBtn;

		btn.disabled = true;
		btn.classList.add('spinning');

		return call(['create', name]).then(res => {
			btn.disabled = false;
			btn.classList.remove('spinning');

			if (res.ok !== true) {
				ui.addNotification(null, E('p', {}, res.error || 'не удалось создать пира'), 'error');
				return;
			}

			this.nameInput.value = '';
			this.showPeer(res);
			return this.refresh();
		});
	},

	showPeer(res) {
		let conf = res.conf || '';
		let qr = null;

		try {
			const svg = uqr.renderSVG(conf, { pixelSize: 4, whiteColor: 'white', blackColor: 'black' });
			// как в штатном luci-proto-wireguard: E(svg) оборачивает узел, стиль навешиваем сами
			qr = Object.assign(E(svg), { style: 'width:100%;height:auto' });
		} catch (e) {
			qr = E('em', {}, 'QR-код не отрисовался: ' + e);
		}

		const pre = E('pre', {
			'style': 'white-space:pre-wrap;word-break:break-all;max-height:200px;overflow:auto;font-size:12px;margin:.5em 0'
		}, conf);

		const download = E('a', {
			'class': 'btn cbi-button',
			'href': 'data:application/octet-stream;base64,' + btoa(conf),
			'download': (res.name || 'wireguard') + '.conf'
		}, 'Скачать .conf');

		// закрытие стирает конфиг из памяти страницы: второй раз он недоступен
		const done = () => {
			conf = '';
			dom.content(pre, []);
			dom.content(qr, []);
			ui.hideModal();
		};

		ui.showModal(`Пир «${res.name}» создан`, [
			E('div', { 'class': 'alert-message warning' }, [
				E('p', {}, 'QR-код и конфиг показываются один раз. Отсканируйте QR приложением WireGuard ' +
					'или сохраните файл: после закрытия окна ключ будет потерян безвозвратно, ' +
					'второй раз его не показать — можно только создать нового пира.')
			]),
			E('div', { 'style': 'width:320px;max-width:100%;margin:0 auto;padding:8px;background:#fff' }, [qr]),
			pre,
			E('div', { 'class': 'right' }, [
				download,
				' ',
				E('button', { 'class': 'btn cbi-button cbi-button-apply', 'click': done }, 'Готово')
			])
		]);
	},

	handleDelete(p) {
		const self = this;

		return new Promise(resolve => {
			ui.showModal(`Удалить пира «${p.name || p.ip}»?`, [
				E('p', {}, 'Устройство потеряет доступ сразу. Если это тот пир, через который вы сейчас ' +
					'подключены к роутеру, панель перестанет открываться — пока не подключитесь другим ' +
					'устройством или пиром. Если телефон не подключается — создайте нового пира.'),
				E('div', { 'class': 'right' }, [
					E('button', {
						'class': 'btn',
						'click': () => { ui.hideModal(); resolve(false); }
					}, 'Отмена'),
					' ',
					E('button', {
						'class': 'btn cbi-button cbi-button-negative',
						'click': () => {
							ui.hideModal();
							call(['delete', p.public_key]).then(res => {
								if (res.ok !== true)
									ui.addNotification(null, E('p', {}, res.error || 'не удалось удалить пира'), 'error');
								return self.refresh();
							}).then(resolve);
						}
					}, 'Удалить')
				])
			]);
		});
	},

	// как в status.js: страница без формы, кнопки «Сохранить» не нужны
	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});

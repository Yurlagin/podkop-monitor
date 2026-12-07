#!/usr/bin/env node
// Проверка страницы LuCI WireGuard без браузера: подменяем LuCI-модули заглушками
// и прогоняем render/create/delete. Ловит синтаксис, падения и потерю "одноразовости" QR.
const fs = require('fs');
const path = require('path');

const VIEW = path.join(__dirname, '..', 'files', 'www', 'luci-static', 'resources', 'view', 'podkop-monitor', 'wireguard.js');

let fails = 0;
const ok = m => console.log('PASS: ' + m);
const no = m => { console.log('FAIL: ' + m); fails++; };
const eq = (a, b, m) => (JSON.stringify(a) === JSON.stringify(b)) ? ok(m) : no(`${m} (получено ${JSON.stringify(a)}, ждали ${JSON.stringify(b)})`);

// ---------- заглушки LuCI ----------
function mkClassList() {
	const set = new Set();
	return { add: c => set.add(c), remove: c => set.delete(c), contains: c => set.has(c) };
}

function E(tag, attrs, children) {
	if (Array.isArray(tag))
		return { tag: null, attrs: {}, children: (attrs || []).flat(Infinity).filter(x => x != null) };

	if (tag && typeof tag === 'object') {           // E(svgElement, {style})
		const wrap = { tag: 'wrapped', attrs: attrs || {}, children: [tag], classList: mkClassList() };
		wrap.appendChild = ch => { wrap.children.push(ch); return ch; };
		return wrap;
	}

	let a = attrs, c = children;
	if (a != null && (typeof a !== 'object' || Array.isArray(a))) { c = a; a = {}; }

	const node = {
		tag,
		attrs: a || {},
		children: (Array.isArray(c) ? c.flat(Infinity) : [c]).filter(x => x != null),
		classList: mkClassList()
	};
	// как настоящий DOM: E() отдаёт узел, в который можно дописывать детей
	node.appendChild = ch => { node.children.push(ch); return ch; };
	return node;
}

function text(node) {
	if (node == null) return '';
	if (typeof node === 'string' || typeof node === 'number') return String(node);
	if (Array.isArray(node)) return node.map(text).join('');
	return (node.children || []).map(text).join('');
}

function find(node, tag) {
	if (!node || typeof node !== 'object') return null;
	if (Array.isArray(node)) {
		for (const ch of node) { const r = find(ch, tag); if (r) return r; }
		return null;
	}
	if (node.tag === tag) return node;
	for (const ch of node.children || []) {
		const r = find(ch, tag);
		if (r) return r;
	}
	return null;
}

function findAll(node, tag, acc = []) {
	if (!node || typeof node !== 'object') return acc;
	if (Array.isArray(node)) { for (const ch of node) findAll(ch, tag, acc); return acc; }
	if (node.tag === tag) acc.push(node);
	for (const ch of node.children || []) findAll(ch, tag, acc);
	return acc;
}

// ---------- состояние заглушек ----------
const state = { execCalls: [], modal: null, hidden: 0, notifications: [], qr: null, poll: [] };

const peers = [
	{ name: 'iPhone', ip: '10.8.0.2', public_key: 'PUB1', endpoint: '1.2.3.4:443', handshake: Math.floor(Date.now() / 1000) - 120, rx: 2048, tx: 1024 },
	{ name: 'Pixel', ip: '10.8.0.3', public_key: 'PUB2', endpoint: '', handshake: 0, rx: 0, tx: 0 }
];

const listAnswer = () => JSON.stringify({
	ok: true, iface: 'wg0', endpoint: '5.253.147.172', port: '443',
	server_ip: '10.8.0.1', peers
});

const fsStub = {
	exec(bin, args) {
		state.execCalls.push([bin, args]);
		const cmd = args[0];
		if (cmd === 'list') return Promise.resolve({ code: 0, stdout: listAnswer(), stderr: '' });
		if (cmd === 'create') return Promise.resolve({
			code: 0,
			stdout: JSON.stringify({
				ok: true, name: args[1] || 'phone', ip: '10.8.0.9', public_key: 'PUBNEW',
				endpoint: '5.253.147.172:443',
				conf: '[Interface]\nPrivateKey = SECRETPRIV\nAddress = 10.8.0.9/32\nDNS = 10.8.0.1\nMTU = 1280\n\n[Peer]\nPublicKey = SRV\nPresharedKey = PSK\nAllowedIPs = 0.0.0.0/0\nEndpoint = 5.253.147.172:443\nPersistentKeepalive = 25'
			}), stderr: ''
		});
		if (cmd === 'delete') return Promise.resolve({ code: 0, stdout: '{"ok":true}', stderr: '' });
		return Promise.resolve({ code: 0, stdout: '{"ok":false,"error":"нет такой команды"}', stderr: '' });
	}
};

const uiStub = {
	createHandlerFn(obj, name, ...args) {
		return (...callArgs) => obj[name].apply(obj, [...args, ...callArgs]);
	},
	showModal(title, body) { state.modal = { title, body }; },
	hideModal() { state.hidden++; state.modal = null; },
	addNotification(a, b, type) { state.notifications.push({ text: text(b), type }); }
};

const domStub = { content(node, value) { node.children = (Array.isArray(value) ? value : [value]).filter(x => x != null && x !== ''); } };
const pollStub = { add(fn, interval) { state.poll.push({ fn, interval }); } };
const uqrStub = { renderSVG(data) { state.qr = data; return { tag: 'svg', attrs: {}, children: [] }; } };
const L = { toArray: v => (v == null ? [] : (Array.isArray(v) ? v : [v])), resolveDefault: (p, d) => Promise.resolve(d) };

// ---------- загрузка вьюхи ----------
let mod;
try {
	const src = fs.readFileSync(VIEW, 'utf8');
	const factory = new Function('view', 'fs', 'ui', 'dom', 'poll', 'uqr', 'E', 'L', '_', 'btoa', src);
	mod = factory({ extend: o => o }, fsStub, uiStub, domStub, pollStub, uqrStub, E, L, s => s,
		s => Buffer.from(s, 'binary').toString('base64'));
	ok('файл разбирается и выполняется');
} catch (e) {
	no('файл не загрузился: ' + e.message);
	process.exit(1);
}

// ---------- 1. render со списком ----------
let node;
mod.load().then(data => {
	if (!data || data.ok !== true) { no('load() не вернул данные'); return; }

	node = mod.render(data);
	ok('render() не упал');

	const page = text(node);
	if (/5\.253\.147\.172:443/.test(page)) ok('на странице есть endpoint и порт 443');
	else no('на странице нет endpoint:443: ' + page.slice(0, 200));

	const rows = findAll(node, 'tr').filter(tr => tr.attrs && tr.attrs['class'] === 'tr' && tr.children.length === 5);
	eq(rows.length, 2, 'в таблице две строки по числу пиров');
	if (rows.some(r => /iPhone/.test(text(r)))) ok('имя пира выводится'); else no('имени пира нет в таблице');
	if (rows.some(r => /не подключался/.test(text(r)))) ok('пир без handshake подписан «не подключался»');
	else no('нет пометки «не подключался»');

	if (state.poll.length > 0) ok('автообновление подключено'); else no('автообновление не подключено');

	// ---------- 2. создание пира ----------
	mod.nameInput.value = '';
	return mod.handleCreate();
}).then(() => {
	const createCall = state.execCalls.find(c => c[1][0] === 'create');
	if (createCall) ok('нажатие кнопки вызывает wg.sh create');
	else no('create не вызван');

	if (state.modal) ok('модалка с QR открылась'); else no('модалка не открылась');
	eq(state.modal.title, 'Пир «phone» создан', 'заголовок модалки с именем');

	const modalText = state.modal ? text(state.modal.body) : '';
	if (/один раз/.test(modalText)) ok('в модалке предупреждение про одноразовость');
	else no('нет предупреждения про одноразовость');

	if (state.qr && /PrivateKey = SECRETPRIV/.test(state.qr)) ok('QR собран из выданного конфига');
	else no('QR не получил конфиг');

	if (/Endpoint = 5\.253\.147\.172:443/.test(modalText)) ok('конфиг показан текстом');
	else no('конфига нет в модалке');

	const pre = find(state.modal.body, 'pre');
	const qrNode = find(state.modal.body, 'wrapped');
	const doneBtn = findAll(state.modal.body, 'button').find(b => /Готово/.test(text(b)));
	if (pre && doneBtn) ok('есть кнопка «Готово»'); else no('нет кнопки «Готово»');

	// нажатие «Готово» обязано стереть и текст конфига, и сам QR из страницы
	doneBtn.attrs.click();
	eq(text(pre), '', 'после «Готово» конфиг стёрт из страницы');
	eq((qrNode.children || []).length, 0, 'после «Готово» узел QR очищен');
	if (state.hidden > 0) ok('модалка закрылась'); else no('модалка не закрылась');
}).then(() => {
	// ---------- 3. состояние ошибки ----------
	const err = mod.render({ ok: false, error: 'интерфейс wg0 не поднят' });
	const t = text(err);
	if (/WireGuard не готов/.test(t)) ok('при ошибке показывается понятный экран');
	else no('нет экрана ошибки');
	if (/wg0 не поднят/.test(t)) ok('текст ошибки доходит до пользователя'); else no('текст ошибки потерян');
}).then(() => {
	// ---------- 4. удаление ----------
	const p = mod.handleDelete(peers[1]);
	const confirmBtn = findAll(state.modal.body, 'button').find(b => text(b) === 'Удалить');
	if (confirmBtn) ok('модалка удаления с кнопкой'); else no('нет кнопки удаления');
	confirmBtn.attrs.click();
	return p;
}).then(() => {
	const del = state.execCalls.find(c => c[1][0] === 'delete');
	if (del && del[1][1] === 'PUB2') ok('удаление вызывает wg.sh delete с ключом пира');
	else no('delete вызван неверно: ' + JSON.stringify(del));
	// страница без формы: кнопки сохранения обязаны быть выключены, иначе LuCI нарисует пустые «Сохранить»
	eq(mod.handleSaveApply, null, 'handleSaveApply выключен');
	eq(mod.handleSave, null, 'handleSave выключен');

	console.log(`\nИТОГ: провалов ${fails}`);
	process.exit(fails ? 1 : 0);
}).catch(e => {
	console.log('FAIL: исключение ' + (e && e.stack || e));
	process.exit(1);
});

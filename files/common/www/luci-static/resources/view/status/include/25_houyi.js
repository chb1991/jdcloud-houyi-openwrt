'use strict';
'require baseclass';
'require rpc';

/*
 * Houyi status panel: NSS/ECM acceleration state and wired port links.
 * Data comes from the authenticated ubus object "houyi" (rpcd exec plugin).
 * No external resources, no polling beyond LuCI's normal status refresh.
 */

var callNss = rpc.declare({ object: 'houyi', method: 'nss', expect: { '': {} } });
var callPorts = rpc.declare({ object: 'houyi', method: 'ports', expect: { '': {} } });

function yesno(v) {
	return v ? '是' : '否';
}

return baseclass.extend({
	title: 'NSS 硬件加速与有线网口',

	load: function() {
		return Promise.all([
			L.resolveDefault(callNss(), {}),
			L.resolveDefault(callPorts(), {})
		]);
	},

	render: function(data) {
		var nss = data[0] || {}, ports = (data[1] || {}).ports || [];
		var accel = nss.ecm_running && nss.qca_nss_drv;

		var table = E('table', { 'class': 'table' }, [
			E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td left', 'width': '33%' }, 'NSS 硬件加速（ECM）'),
				E('td', { 'class': 'td left' }, accel ? '工作中' : '未工作')
			]),
			E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td left' }, 'NSS 驱动 / 数据平面 / SSDK'),
				E('td', { 'class': 'td left' }, [yesno(nss.qca_nss_drv), yesno(nss.qca_nss_dp), yesno(nss.qca_ssdk)].join(' / '))
			]),
			E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td left' }, 'ECM 跟踪连接数'),
				E('td', { 'class': 'td left' }, (nss.ecm_connections != null) ? String(nss.ecm_connections) : '-')
			]),
			E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td left' }, '连接跟踪条目'),
				E('td', { 'class': 'td left' }, (nss.conntrack != null) ? String(nss.conntrack) : '-')
			]),
			E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td left' }, 'ECM 开机启用'),
				E('td', { 'class': 'td left' }, yesno(nss.ecm_boot_enabled))
			])
		]);

		var ptable = E('table', { 'class': 'table' }, [
			E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, '网口'),
				E('th', { 'class': 'th' }, '链路'),
				E('th', { 'class': 'th' }, '速率'),
				E('th', { 'class': 'th' }, '双工')
			])
		]);

		ports.forEach(function(p) {
			ptable.appendChild(E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td' }, p.name || '-'),
				E('td', { 'class': 'td' }, p.link || '-'),
				E('td', { 'class': 'td' }, p.speed || '-'),
				E('td', { 'class': 'td' }, p.duplex || '-')
			]));
		});

		return E('div', {}, [table, ptable]);
	}
});

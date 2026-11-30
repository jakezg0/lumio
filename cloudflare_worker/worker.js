/**
 * Lumio <-> Kaspi Магазин — 24/7 Production Cloudflare Worker
 *
 * Возможности:
 * 1. Cron Trigger (каждые 5 мин): опрашивает Kaspi Merchant API v2 даже когда телефон выключен.
 * 2. Защита от оверселлинга 24/7: если на Kaspi пришёл новый заказ, ещё не синхронизированный
 *    с Lumio, Worker мгновенно вычитает его количество из XML-прайс-листа.
 * 3. Прямая HTTPS-ссылка GET /kaspi.xml без 302 редиректов для Кабинета продавца Kaspi.
 * 4. Безопасный прокси для Lumio: KASPI_API_TOKEN хранится только в секретах Cloudflare,
 *    на телефоне продавца хранится лишь FEED_SECRET.
 * 5. Опциональные мгновенные уведомления в Telegram о новых заказах и отменах.
 *
 * Привязки Cloudflare:
 * - KV Namespace: KASPI_KV
 * - Secrets (обязательно): FEED_SECRET, KASPI_API_TOKEN
 * - Secrets (опционально): TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID
 */

const KASPI_API_BASE = 'https://kaspi.kz/shop/api/v2';

const KV_KEYS = {
  CATALOG: 'lumio_catalog_v1',
  XML: 'kaspi_catalog_xml',
  XML_UPDATED_AT: 'kaspi_xml_updated_at',
  XML_OFFERS_COUNT: 'kaspi_xml_offers_count',
  ORDERS: 'kaspi_orders_v1',
  IMPORTED_IDS: 'lumio_imported_order_ids_v1',
  SKU_CACHE: 'kaspi_entry_sku_cache_v1',
  LAST_CRON_AT: 'kaspi_last_cron_at',
  LAST_CRON_ERROR: 'kaspi_last_cron_error',
  NOTIFIED_IDS: 'kaspi_notified_order_states_v1',
};

const CANCELLED_STATUSES = new Set([
  'CANCELLED',
  'CANCELLING',
  'RETURNED',
  'KASPI_DELIVERY_RETURN_REQUESTED',
  'RETURN_ACCEPTED_BY_MERCHANT',
]);

function jsonResponse(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
    },
  });
}

function checkSecret(request, env) {
  const expected = String(env.FEED_SECRET || '').trim();
  if (!expected) return true;
  const provided = String(request.headers.get('X-Feed-Secret') || '').trim();
  return provided === expected;
}

function xmlEscape(val) {
  return String(val ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

function formatXmlDate(date = new Date()) {
  const pad = (n) => String(n).padStart(2, '0');
  // Almaty / Astana UTC+5
  const tz = new Date(date.getTime() + 5 * 60 * 60 * 1000);
  return `${tz.getUTCFullYear()}-${pad(tz.getUTCMonth() + 1)}-${pad(tz.getUTCDate())}T${pad(tz.getUTCHours())}:${pad(tz.getUTCMinutes())}:${pad(tz.getUTCSeconds())}`;
}

async function kvGetJson(env, key, fallback) {
  const raw = await env.KASPI_KV.get(key);
  if (!raw) return fallback;
  try {
    return JSON.parse(raw);
  } catch {
    return fallback;
  }
}

async function kaspiApiFetch(env, pathAndQuery, options = {}) {
  const token = String(env.KASPI_API_TOKEN || '').trim();
  if (!token) {
    throw new Error('KASPI_API_TOKEN secret is not configured in Cloudflare Worker');
  }
  const url = pathAndQuery.startsWith('http')
    ? pathAndQuery
    : `${KASPI_API_BASE}${pathAndQuery}`;

  const resp = await fetch(url, {
    method: options.method || 'GET',
    headers: {
      'X-Auth-Token': token,
      Accept: 'application/vnd.api+json',
      'Content-Type': 'application/vnd.api+json',
    },
    body: options.body ? JSON.stringify(options.body) : undefined,
  });

  const text = await resp.text();
  if (!resp.ok) {
    throw new Error(`Kaspi API HTTP ${resp.status}: ${text.slice(0, 300)}`);
  }
  return text.trim() ? JSON.parse(text) : {};
}

function parseEntryObject(entryObj, includedProducts, skuCache) {
  const entryId = String(entryObj.id || '').trim();
  const attrs = entryObj.attributes || {};
  const qty = Number(attrs.quantity || 1);
  const basePrice = Number(attrs.basePrice || 0);
  const totalPrice = Number(attrs.totalPrice ?? basePrice * qty);
  const unitPrice = basePrice > 0 ? basePrice : qty > 0 ? totalPrice / qty : totalPrice;
  const offer = attrs.offer || {};

  let sku = String(offer.code || attrs.sku || '').trim();
  let name = String(offer.name || attrs.name || '').trim();

  if ((!sku || !name) && entryObj.relationships?.product?.data?.id) {
    const prod = includedProducts[String(entryObj.relationships.product.data.id)];
    if (prod?.attributes) {
      if (!sku) sku = String(prod.attributes.code || '').trim();
      if (!name) name = String(prod.attributes.name || '').trim();
    }
  }

  if ((!sku || !name) && entryId && skuCache[entryId]) {
    if (!sku) sku = skuCache[entryId].sku || '';
    if (!name) name = skuCache[entryId].name || '';
  }

  return {
    entryId,
    sku,
    name: name || (sku ? `Kaspi SKU ${sku}` : 'Kaspi Item'),
    quantity: qty > 0 ? qty : 1,
    unitPrice,
    totalPrice,
  };
}

async function pollOrdersFromKaspi(env, daysBack = 5) {
  const now = Date.now();
  const sinceMs = now - Math.min(Math.max(daysBack, 1), 14) * 24 * 60 * 60 * 1000;
  const states = ['NEW', 'SIGN_REQUIRED', 'PICKUP', 'DELIVERY', 'KASPI_DELIVERY', 'ARCHIVE'];

  const skuCache = await kvGetJson(env, KV_KEYS.SKU_CACHE, {});
  let skuCacheDirty = false;
  const ordersById = {};

  for (const state of states) {
    const query =
      `/orders?page[number]=0&page[size]=50` +
      `&filter[orders][state]=${encodeURIComponent(state)}` +
      `&filter[orders][creationDate][$ge]=${sinceMs}` +
      `&filter[orders][creationDate][$le]=${now}` +
      `&include[orders]=entries`;

    const decoded = await kaspiApiFetch(env, query);
    const dataList = Array.isArray(decoded.data) ? decoded.data : [];
    const included = Array.isArray(decoded.included) ? decoded.included : [];

    const includedEntries = {};
    const includedProducts = {};
    for (const item of included) {
      if (!item || !item.id) continue;
      if (item.type === 'orderentries') {
        includedEntries[String(item.id)] = item;
      } else if (item.type === 'masterproducts' || item.type === 'merchantproducts') {
        includedProducts[String(item.id)] = item;
      }
    }

    for (const raw of dataList) {
      const id = String(raw.id || '').trim();
      if (!id) continue;
      const attrs = raw.attributes || {};
      const customer = attrs.customer || {};
      const customerName = [customer.firstName || '', customer.lastName || '']
        .map((s) => String(s).trim())
        .filter(Boolean)
        .join(' ');

      const items = [];
      const entryRefs = raw.relationships?.entries?.data || [];
      for (const ref of entryRefs) {
        const entryObj = includedEntries[String(ref.id || '')];
        if (entryObj) {
          items.push(parseEntryObject(entryObj, includedProducts, skuCache));
        }
      }

      ordersById[id] = {
        id,
        code: String(attrs.code || id).trim(),
        state: String(attrs.state || state).trim(),
        status: String(attrs.status || '').trim(),
        totalPrice: Number(attrs.totalPrice || 0),
        customerName,
        customerPhone: String(customer.cellPhone || '').trim(),
        creationDateMs: Number(attrs.creationDate || now),
        preOrder: attrs.preOrder === true,
        deliveryMode: String(attrs.deliveryMode || '').trim(),
        items,
      };
    }
  }

  // Resolve missing entries or SKUs
  const orders = Object.values(ordersById);
  for (const order of orders) {
    if (order.items.length === 0) {
      try {
        const entriesResp = await kaspiApiFetch(env, `/orders/${encodeURIComponent(order.id)}/entries`);
        const rawEntries = Array.isArray(entriesResp.data) ? entriesResp.data : [];
        order.items = rawEntries.map((e) => parseEntryObject(e, {}, skuCache));
      } catch {
        // Keep order without entries if transient failure
      }
    }
    for (const item of order.items) {
      if (!item.sku && item.entryId) {
        try {
          const prodResp = await kaspiApiFetch(
            env,
            `/orderentries/${encodeURIComponent(item.entryId)}/product`,
          );
          const pAttrs = prodResp.data?.attributes || {};
          const resolvedSku = String(pAttrs.code || '').trim();
          const resolvedName = String(pAttrs.name || '').trim();
          if (resolvedSku) item.sku = resolvedSku;
          if (resolvedName) item.name = resolvedName;
          if (resolvedSku || resolvedName) {
            skuCache[item.entryId] = { sku: item.sku, name: item.name };
            skuCacheDirty = true;
          }
        } catch {
          // Non-fatal
        }
      }
    }
  }

  orders.sort((a, b) => b.creationDateMs - a.creationDateMs);

  // Merge with recent cached orders (keep last 30 days / max 400 orders)
  const existingOrders = await kvGetJson(env, KV_KEYS.ORDERS, []);
  const merged = {};
  const retentionCutoff = now - 30 * 24 * 60 * 60 * 1000;
  for (const old of existingOrders) {
    if (old && old.id && Number(old.creationDateMs || 0) >= retentionCutoff) {
      merged[old.id] = old;
    }
  }
  for (const fresh of orders) {
    merged[fresh.id] = fresh;
  }

  const finalOrders = Object.values(merged)
    .sort((a, b) => b.creationDateMs - a.creationDateMs)
    .slice(0, 400);

  await env.KASPI_KV.put(KV_KEYS.ORDERS, JSON.stringify(finalOrders));

  if (skuCacheDirty) {
    // Keep cache bounded to last 1000 entries
    const keys = Object.keys(skuCache);
    if (keys.length > 1000) {
      for (const k of keys.slice(0, keys.length - 1000)) {
        delete skuCache[k];
      }
    }
    await env.KASPI_KV.put(KV_KEYS.SKU_CACHE, JSON.stringify(skuCache));
  }

  return finalOrders;
}

/**
 * Computes SKU quantities ordered on Kaspi that have NOT yet been imported/confirmed by Lumio.
 * This prevents overselling 24/7 while the phone is offline.
 */
export function computePendingDeductions(orders, importedOrderIds, catalogPushedAtMs = 0) {
  const importedSet = new Set((importedOrderIds || []).map((id) => String(id).trim()));
  const pendingBySku = {};
  let pendingOrdersCount = 0;

  for (const order of orders || []) {
    if (!order || !order.id) continue;
    const extId = `kaspi_${order.id}`;
    if (importedSet.has(extId) || importedSet.has(String(order.id))) {
      continue;
    }
    if (CANCELLED_STATUSES.has(String(order.status || ''))) {
      continue;
    }
    // Only deduct recent orders (within 7 days) or orders created after catalog sync
    const createdMs = Number(order.creationDateMs || 0);
    if (catalogPushedAtMs > 0 && createdMs > 0 && createdMs < catalogPushedAtMs - 7 * 86400000) {
      continue;
    }
    pendingOrdersCount += 1;
    for (const item of order.items || []) {
      const sku = String(item.sku || '').trim().toLowerCase();
      const qty = Number(item.quantity || 0);
      if (sku && qty > 0) {
        pendingBySku[sku] = (pendingBySku[sku] || 0) + qty;
      }
    }
  }

  return { pendingBySku, pendingOrdersCount };
}

/**
 * Generates Kaspi XML price list from stored Lumio catalog snapshot + pending server-side deductions.
 */
export function buildXmlFromCatalog(catalog, pendingBySku = {}, now = new Date()) {
  const company = String(catalog.companyName || 'Lumio').trim() || 'Lumio';
  const merchantId = String(catalog.merchantId || '').trim();
  const storeId = String(catalog.storeId || 'PP1').trim() || 'PP1';
  const reserve = Math.max(0, Number(catalog.stockReserve || 0));
  const offers = Array.isArray(catalog.offers) ? catalog.offers : [];

  const lines = [
    '<?xml version="1.0" encoding="utf-8"?>',
    `<kaspi_catalog date="${formatXmlDate(now)}" xmlns="kaspiShopping" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="kaspiShopping http://kaspi.kz/kaspishopping.xsd">`,
    `  <company>${xmlEscape(company)}</company>`,
    `  <merchantid>${xmlEscape(merchantId)}</merchantid>`,
    '  <offers>',
  ];

  let includedCount = 0;
  for (const offer of offers) {
    const sku = String(offer.sku || '').trim();
    const price = Math.round(Number(offer.price || 0));
    if (!sku || price <= 0) continue;

    const baseStock = Math.floor(Number(offer.stock || 0));
    const pendingDeduct = Math.ceil(Number(pendingBySku[sku.toLowerCase()] || 0));
    const availableQty = baseStock - reserve - pendingDeduct;
    const preOrderDays = Math.min(30, Math.max(0, Math.floor(Number(offer.preOrderDays || 0))));

    let availabilityTag;
    if (availableQty >= 1) {
      availabilityTag = `<availability available="yes" storeId="${xmlEscape(storeId)}" stockCount="${availableQty}"/>`;
    } else if (preOrderDays > 0) {
      availabilityTag = `<availability available="yes" storeId="${xmlEscape(storeId)}" preOrder="${preOrderDays}"/>`;
    } else {
      availabilityTag = `<availability available="no" storeId="${xmlEscape(storeId)}" stockCount="0"/>`;
    }

    lines.push(`    <offer sku="${xmlEscape(sku)}">`);
    lines.push(`      <model>${xmlEscape(offer.model || sku)}</model>`);
    if (offer.brand && String(offer.brand).trim()) {
      lines.push(`      <brand>${xmlEscape(String(offer.brand).trim())}</brand>`);
    }
    lines.push('      <availabilities>');
    lines.push(`        ${availabilityTag}`);
    lines.push('      </availabilities>');
    lines.push(`      <price>${price}</price>`);
    lines.push('    </offer>');
    includedCount += 1;
  }

  lines.push('  </offers>');
  lines.push('</kaspi_catalog>');

  return { xml: `${lines.join('\n')}\n`, includedCount };
}

async function rebuildAndStoreXmlIfCatalogExists(env, ordersOverride = null, importedIdsOverride = null) {
  const catalog = await kvGetJson(env, KV_KEYS.CATALOG, null);
  if (!catalog) {
    return { rebuilt: false, offersCount: 0, pendingOrdersCount: 0 };
  }
  const orders = ordersOverride || (await kvGetJson(env, KV_KEYS.ORDERS, []));
  const importedIds = importedIdsOverride || (await kvGetJson(env, KV_KEYS.IMPORTED_IDS, []));
  const { pendingBySku, pendingOrdersCount } = computePendingDeductions(
    orders,
    importedIds,
    Number(catalog.pushedAtMs || 0),
  );
  const { xml, includedCount } = buildXmlFromCatalog(catalog, pendingBySku);
  const updatedAt = new Date().toISOString();

  await env.KASPI_KV.put(KV_KEYS.XML, xml);
  await env.KASPI_KV.put(KV_KEYS.XML_UPDATED_AT, updatedAt);
  await env.KASPI_KV.put(KV_KEYS.XML_OFFERS_COUNT, String(includedCount));

  return { rebuilt: true, offersCount: includedCount, pendingOrdersCount, updatedAt };
}

async function sendTelegramNotificationsIfConfigured(env, orders) {
  const botToken = String(env.TELEGRAM_BOT_TOKEN || '').trim();
  const chatId = String(env.TELEGRAM_CHAT_ID || '').trim();
  if (!botToken || !chatId || !Array.isArray(orders) || orders.length === 0) return;

  const notified = await kvGetJson(env, KV_KEYS.NOTIFIED_IDS, {});
  let dirty = false;

  for (const order of orders.slice(0, 20)) {
    const prevStatus = notified[order.id];
    const curStatus = String(order.status || '');
    const isNew = !prevStatus && !CANCELLED_STATUSES.has(curStatus);
    const becameCancelled =
      prevStatus && !CANCELLED_STATUSES.has(prevStatus) && CANCELLED_STATUSES.has(curStatus);

    if (!isNew && !becameCancelled) {
      if (!prevStatus) {
        notified[order.id] = curStatus;
        dirty = true;
      }
      continue;
    }

    const itemsSummary = (order.items || [])
      .map((i) => `• ${i.name} ×${i.quantity} (${Math.round(i.unitPrice)} ₸)`)
      .join('\n');
    const header = becameCancelled
      ? `❌ Отмена заказа Kaspi #${order.code} (${curStatus})`
      : `🛒 Новый заказ Kaspi #${order.code}`;
    const text =
      `${header}\n` +
      `Сумма: ${Math.round(order.totalPrice)} ₸\n` +
      (order.customerName ? `Клиент: ${order.customerName}\n` : '') +
      (itemsSummary ? `${itemsSummary}` : '');

    try {
      await fetch(`https://api.telegram.org/bot${botToken}/sendMessage`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ chat_id: chatId, text }),
      });
      notified[order.id] = curStatus;
      dirty = true;
    } catch {
      // Non-fatal
    }
  }

  if (dirty) {
    const keys = Object.keys(notified);
    if (keys.length > 500) {
      for (const k of keys.slice(0, keys.length - 500)) {
        delete notified[k];
      }
    }
    await env.KASPI_KV.put(KV_KEYS.NOTIFIED_IDS, JSON.stringify(notified));
  }
}

async function runScheduledSync(env) {
  const startedAt = new Date().toISOString();
  try {
    const hasToken = Boolean(String(env.KASPI_API_TOKEN || '').trim());
    let orders = [];
    if (hasToken) {
      orders = await pollOrdersFromKaspi(env, 5);
      await rebuildAndStoreXmlIfCatalogExists(env, orders);
      await sendTelegramNotificationsIfConfigured(env, orders);
    }
    await env.KASPI_KV.put(KV_KEYS.LAST_CRON_AT, startedAt);
    await env.KASPI_KV.put(KV_KEYS.LAST_CRON_ERROR, '');
    return { ok: true, ordersCount: orders.length, syncedAt: startedAt };
  } catch (err) {
    await env.KASPI_KV.put(KV_KEYS.LAST_CRON_AT, startedAt);
    await env.KASPI_KV.put(KV_KEYS.LAST_CRON_ERROR, String(err));
    throw err;
  }
}

export default {
  async scheduled(_event, env, ctx) {
    ctx.waitUntil(runScheduledSync(env).catch(() => {}));
  },

  async fetch(request, env) {
    const url = new URL(request.url);
    const path = url.pathname.replace(/\/+$/, '') || '/';

    // 1. Public direct XML feed for Kaspi Merchant Cabinet (NO secret required, NO 302 redirect)
    if (request.method === 'GET' && (path === '/kaspi.xml' || path === '/')) {
      const xml = await env.KASPI_KV.get(KV_KEYS.XML);
      if (!xml) {
        return new Response('XML price list is not uploaded yet', { status: 404 });
      }
      return new Response(xml, {
        status: 200,
        headers: {
          'Content-Type': 'application/xml; charset=utf-8',
          'Cache-Control': 'no-cache, no-store, must-revalidate',
        },
      });
    }

    // All management/proxy endpoints require X-Feed-Secret
    if (!checkSecret(request, env)) {
      return jsonResponse({ ok: false, error: 'Invalid X-Feed-Secret' }, 403);
    }

    try {
      // 2. Health check for Lumio UI
      if (request.method === 'GET' && path === '/health') {
        const [
          xmlUpdatedAt,
          offersCountRaw,
          lastCronAt,
          lastCronError,
          orders,
          importedIds,
          catalog,
        ] = await Promise.all([
          env.KASPI_KV.get(KV_KEYS.XML_UPDATED_AT),
          env.KASPI_KV.get(KV_KEYS.XML_OFFERS_COUNT),
          env.KASPI_KV.get(KV_KEYS.LAST_CRON_AT),
          env.KASPI_KV.get(KV_KEYS.LAST_CRON_ERROR),
          kvGetJson(env, KV_KEYS.ORDERS, []),
          kvGetJson(env, KV_KEYS.IMPORTED_IDS, []),
          kvGetJson(env, KV_KEYS.CATALOG, null),
        ]);
        const { pendingOrdersCount } = computePendingDeductions(
          orders,
          importedIds,
          Number(catalog?.pushedAtMs || 0),
        );
        return jsonResponse({
          ok: true,
          mode: '24x7-cron',
          hasFeed: Boolean(xmlUpdatedAt),
          offersCount: Number(offersCountRaw || 0),
          cachedOrdersCount: orders.length,
          pendingDeductionsCount: pendingOrdersCount,
          hasKaspiToken: Boolean(String(env.KASPI_API_TOKEN || '').trim()),
          hasTelegram: Boolean(
            String(env.TELEGRAM_BOT_TOKEN || '').trim() &&
              String(env.TELEGRAM_CHAT_ID || '').trim(),
          ),
          xmlUpdatedAt: xmlUpdatedAt || '',
          lastCronAt: lastCronAt || '',
          lastCronError: lastCronError || '',
        });
      }

      // 3. Structured catalog sync from Lumio -> stores catalog + rebuilds XML with pending deductions
      if (request.method === 'POST' && path === '/sync-catalog') {
        const body = await request.json();
        const catalog = {
          merchantId: String(body.merchantId || '').trim(),
          companyName: String(body.companyName || 'Lumio').trim(),
          storeId: String(body.storeId || 'PP1').trim() || 'PP1',
          stockReserve: Number(body.stockReserve || 0),
          pushedAtMs: Date.now(),
          offers: Array.isArray(body.offers) ? body.offers : [],
        };
        await env.KASPI_KV.put(KV_KEYS.CATALOG, JSON.stringify(catalog));

        let importedIds = await kvGetJson(env, KV_KEYS.IMPORTED_IDS, []);
        if (Array.isArray(body.importedOrderIds) && body.importedOrderIds.length > 0) {
          const mergedIds = Array.from(
            new Set([
              ...importedIds,
              ...body.importedOrderIds.map((x) => String(x).trim()).filter(Boolean),
            ]),
          ).slice(-1000);
          importedIds = mergedIds;
          await env.KASPI_KV.put(KV_KEYS.IMPORTED_IDS, JSON.stringify(mergedIds));
        }

        const rebuilt = await rebuildAndStoreXmlIfCatalogExists(env, null, importedIds);
        return jsonResponse({
          ok: true,
          offersCount: rebuilt.offersCount,
          pendingOrdersCount: rebuilt.pendingOrdersCount,
          updatedAt: rebuilt.updatedAt,
        });
      }

      // 4. Raw XML upload (backwards compatible)
      if (request.method === 'POST' && path === '/update-kaspi') {
        const xml = await request.text();
        if (!xml.includes('<kaspi_catalog')) {
          return jsonResponse({ ok: false, error: 'Invalid Kaspi XML payload' }, 400);
        }
        const updatedAt = new Date().toISOString();
        const count = (xml.match(/<offer\s/g) || []).length;
        await env.KASPI_KV.put(KV_KEYS.XML, xml);
        await env.KASPI_KV.put(KV_KEYS.XML_UPDATED_AT, updatedAt);
        await env.KASPI_KV.put(KV_KEYS.XML_OFFERS_COUNT, String(count));
        return jsonResponse({ ok: true, offersCount: count, bytes: xml.length, updatedAt });
      }

      // 5. Fetch orders for Lumio (?refresh=1 forces immediate poll from Kaspi API v2)
      if (request.method === 'GET' && path === '/orders') {
        const refresh = url.searchParams.get('refresh') === '1';
        const days = Number(url.searchParams.get('days') || 7);
        let orders;
        if (refresh && String(env.KASPI_API_TOKEN || '').trim()) {
          orders = await pollOrdersFromKaspi(env, days);
          await rebuildAndStoreXmlIfCatalogExists(env, orders);
          await env.KASPI_KV.put(KV_KEYS.LAST_CRON_AT, new Date().toISOString());
          await env.KASPI_KV.put(KV_KEYS.LAST_CRON_ERROR, '');
        } else {
          orders = await kvGetJson(env, KV_KEYS.ORDERS, []);
        }
        return jsonResponse({
          ok: true,
          orders,
          lastCronAt: (await env.KASPI_KV.get(KV_KEYS.LAST_CRON_AT)) || '',
        });
      }

      // 6. Accept order via Worker (keeps KASPI_API_TOKEN off the phone)
      if (request.method === 'POST' && path === '/orders/accept') {
        const body = await request.json();
        const orderId = String(body.orderId || '').trim();
        const orderCode = String(body.orderCode || '').trim();
        if (!orderId || !orderCode) {
          return jsonResponse({ ok: false, error: 'orderId and orderCode required' }, 400);
        }
        await kaspiApiFetch(env, '/orders', {
          method: 'POST',
          body: {
            data: {
              type: 'orders',
              id: orderId,
              attributes: { code: orderCode, status: 'ACCEPTED_BY_MERCHANT' },
            },
          },
        });
        const orders = await kvGetJson(env, KV_KEYS.ORDERS, []);
        for (const o of orders) {
          if (String(o.id) === orderId) o.status = 'ACCEPTED_BY_MERCHANT';
        }
        await env.KASPI_KV.put(KV_KEYS.ORDERS, JSON.stringify(orders));
        return jsonResponse({ ok: true, status: 'ACCEPTED_BY_MERCHANT' });
      }

      // 7. Cancel order via Worker
      if (request.method === 'POST' && path === '/orders/cancel') {
        const body = await request.json();
        const orderId = String(body.orderId || '').trim();
        const orderCode = String(body.orderCode || '').trim();
        const reason = String(body.reason || 'MERCHANT_OUT_OF_STOCK').trim();
        if (!orderId || !orderCode) {
          return jsonResponse({ ok: false, error: 'orderId and orderCode required' }, 400);
        }
        await kaspiApiFetch(env, '/orders', {
          method: 'POST',
          body: {
            data: {
              type: 'orders',
              id: orderId,
              attributes: {
                code: orderCode,
                status: 'CANCELLED',
                cancellationReason: reason,
              },
            },
          },
        });
        const orders = await kvGetJson(env, KV_KEYS.ORDERS, []);
        for (const o of orders) {
          if (String(o.id) === orderId) o.status = 'CANCELLED';
        }
        await env.KASPI_KV.put(KV_KEYS.ORDERS, JSON.stringify(orders));
        await rebuildAndStoreXmlIfCatalogExists(env, orders);
        return jsonResponse({ ok: true, status: 'CANCELLED' });
      }

      return jsonResponse({ ok: false, error: 'Not found' }, 404);
    } catch (err) {
      return jsonResponse({ ok: false, error: String(err) }, 500);
    }
  },
};

'use strict';
/* Keyset pagination for high-volume operational lists. */
(() => {
  const API = window.OB;
  const CURSOR_COLS = {
    orders: { key: 'order_date', tie: 'id', order: 'desc', type: 'date_uuid' },
    customers: { key: 'id', order: 'asc', type: 'uuid' },
    workers: { key: 'id', order: 'asc', type: 'uuid' },
    stock: { key: 'item_id', order: 'asc', type: 'uuid' },
    cash: { key: 'txn_date', tie: 'id', order: 'desc', type: 'date_uuid' },
    cut_orders: { key: 'cut_date', tie: 'id', order: 'desc', type: 'date_uuid' },
  };
  const FILTER_COLS = { orders: ['status'], cash: ['account_id'] };
  const SEARCH_COLS = {
    customers: ['name', 'code', 'phone'],
    workers: ['code', 'name', 'phone'],
    stock: ['name', 'code'],
    cut_orders: ['code', 'order_code', 'customer_name'],
  };
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

  const viewPage = async (name, params = {}, options = {}) => {
    const spec = CURSOR_COLS[name];
    if (!spec) throw new Error('E_PAGING_UNSUPPORTED|' + name);
    const key = spec.key;
    const size = Math.max(1, Math.min(100, Math.floor(Number(options.limit) || 100)));
    const cursor = options.cursor || null;
    if (cursor && (spec.type === 'date_uuid'
      ? (!/^\d{4}-\d{2}-\d{2}$/.test(String(cursor.date || '')) || !UUID.test(String(cursor.id || '')))
      : !UUID.test(String(cursor)))) throw new Error('E_PAGING_CURSOR');
    const query = [];
    Object.entries(params || {}).forEach(([col, value]) => {
      if ((FILTER_COLS[name] || []).includes(col) && value !== '' && value != null) {
        query.push(encodeURIComponent(col) + '=eq.' + encodeURIComponent(value));
      }
    });
    if (cursor) {
      if (spec.type === 'date_uuid') {
        const expr = '(' + key + '.lt.' + cursor.date + ',and(' + key + '.eq.' + cursor.date
          + ',' + spec.tie + '.lt.' + cursor.id + '))';
        query.push('or=' + encodeURIComponent(expr));
      } else query.push(encodeURIComponent(key) + '=gt.' + encodeURIComponent(cursor));
    }
    const dateRange = options.dateRange || null;
    if (dateRange && (dateRange.from || dateRange.to)) {
      const dateColumn = ({ orders: 'order_date', cut_orders: 'cut_date', cash: 'txn_date' })[name];
      if (!dateColumn) throw new Error('E_PAGING_DATE_FILTER_UNSUPPORTED|' + name);
      const conditions = [];
      if (dateRange.from) conditions.push(dateColumn + '.gte.' + String(dateRange.from));
      if (dateRange.to) conditions.push(dateColumn + '.lte.' + String(dateRange.to));
      if (conditions.length) query.push('and=' + encodeURIComponent('(' + conditions.join(',') + ')'));
    }
    const rawSearch = options.search && String(options.search.value || '').trim().slice(0, 100);
    if (rawSearch) {
      const allowed = SEARCH_COLS[name] || [];
      const columns = Array.isArray(options.search.columns)
        ? options.search.columns.filter((col) => allowed.includes(col)) : allowed;
      const term = rawSearch.replace(/[,*()"\\%_]/g, ' ').replace(/\s+/g, ' ').trim();
      if (columns.length && term) {
        query.push('or=' + encodeURIComponent('('
          + columns.map((col) => col + '.ilike.*' + term + '*').join(',') + ')'));
      }
    }
    const ordering = key + '.' + spec.order + (spec.tie ? ',' + spec.tie + '.' + spec.order : '');
    query.push('order=' + encodeURIComponent(ordering));
    query.push('limit=' + (size + 1));
    const received = await API.readViewQuery(name, query.join('&'), {
      params, cursor, size, search: options.search || null, dateRange: dateRange || null,
    });
    const hasMore = received.length > size;
    const rows = hasMore ? received.slice(0, size) : received;
    const last = rows[rows.length - 1];
    const nextCursor = hasMore && last
      ? (spec.type === 'date_uuid' ? { date: last[key], id: last[spec.tie] } : last[key]) : null;
    if (hasMore && (!nextCursor || (spec.tie && (!nextCursor.date || !nextCursor.id)))) {
      throw new Error('E_PAGING_CURSOR_MISSING|' + name);
    }
    if (cursor && nextCursor) {
      const advanced = spec.type === 'date_uuid'
        ? (nextCursor.date < cursor.date || (nextCursor.date === cursor.date && nextCursor.id < cursor.id))
        : String(nextCursor) > String(cursor);
      if (!advanced) throw new Error('E_PAGING_CURSOR_STALLED|' + name);
    }
    return { rows, hasMore, nextCursor, pageSize: size };
  };

  const viewAllPages = async (name, params = {}, options = {}) => {
    const size = Math.max(1, Math.min(100, Number(options.limit) || 100));
    const maxRows = Math.max(size, Number(options.maxRows) || 100000);
    const rows = [];
    let cursor = null;
    while (rows.length < maxRows) {
      const page = await viewPage(name, params, { ...options, limit: size, cursor });
      rows.push(...page.rows);
      if (!page.hasMore) break;
      if (!page.nextCursor || !page.rows.length) throw new Error('E_PAGING_CURSOR_MISSING|' + name);
      if (rows.length >= maxRows) throw new Error('E_PAGING_MAX_ROWS|' + name);
      cursor = page.nextCursor;
    }
    return rows;
  };
  API.viewPage = viewPage;
  API.viewAllPages = viewAllPages;
})();

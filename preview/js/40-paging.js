'use strict';
/* Keyset pagination for high-volume operational lists. */
(() => {
  const API = window.OB;
  const CURSOR_COLS = { orders: 'id', customers: 'id', workers: 'id', stock: 'item_id' };
  const FILTER_COLS = { orders: ['status'] };
  const SEARCH_COLS = {
    customers: ['name', 'code', 'phone'],
    workers: ['code', 'name', 'phone'],
    stock: ['name', 'code'],
  };
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

  const viewPage = async (name, params = {}, options = {}) => {
    const key = CURSOR_COLS[name];
    if (!key) throw new Error('E_PAGING_UNSUPPORTED|' + name);
    const size = Math.max(1, Math.min(100, Math.floor(Number(options.limit) || 100)));
    const cursor = options.cursor || null;
    if (cursor && !UUID.test(String(cursor))) throw new Error('E_PAGING_CURSOR');
    const query = [];
    Object.entries(params || {}).forEach(([col, value]) => {
      if ((FILTER_COLS[name] || []).includes(col) && value !== '' && value != null) {
        query.push(encodeURIComponent(col) + '=eq.' + encodeURIComponent(value));
      }
    });
    if (cursor) query.push(encodeURIComponent(key) + '=gt.' + encodeURIComponent(cursor));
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
    query.push('order=' + encodeURIComponent(key + '.asc'));
    query.push('limit=' + (size + 1));
    const received = await API.readViewQuery(name, query.join('&'), {
      params, cursor, size, search: options.search || null,
    });
    const hasMore = received.length > size;
    const rows = hasMore ? received.slice(0, size) : received;
    const nextCursor = hasMore && rows.length ? rows[rows.length - 1][key] : null;
    if (hasMore && !nextCursor) throw new Error('E_PAGING_CURSOR_MISSING|' + name);
    if (cursor && nextCursor && String(nextCursor) <= String(cursor)) {
      throw new Error('E_PAGING_CURSOR_STALLED|' + name);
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

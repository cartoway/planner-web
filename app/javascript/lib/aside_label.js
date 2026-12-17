// Live operation aside labels from data-live-i18n (page locale — not the Delayed Job /
// device worker locale). Kind templates come from OperationStops::Asides.live_i18n.
// status / delay stay special-cased (same as Asides#label_for); delay template is a follow-up.

export function asideLabel (item, payload, i18n) {
  if (!item || !i18n) return null

  const kind = item.kind
  if (kind === 'status') return statusLabel(payload, i18n)
  if (kind === 'delay') return delayLabel(item.count)

  const template = i18n[kind]
  if (template == null || template === '') return null

  const placeholder = i18n.count_placeholder
  if (placeholder == null || item.count == null) return String(template)

  // split/join: Node in test image may predate String.replaceAll
  return String(template).split(placeholder).join(String(item.count))
}

function statusLabel (payload, i18n) {
  const status = String((payload && payload.status) || '').toLowerCase()
  if (!status) return null

  const stopKind = (payload && payload.kind) || 'visit'
  const byKind = { rest: i18n.stop_rest_status, store: i18n.stop_store_status }[stopKind]
  return (byKind && byKind[status]) || (i18n.stop_status && i18n.stop_status[status]) || payload.status || null
}

function delayLabel (count) {
  if (count == null) return null
  const n = Number(count)
  return n > 0 ? `+${n} min` : `${n} min`
}

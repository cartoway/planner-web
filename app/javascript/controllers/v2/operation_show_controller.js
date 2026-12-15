import { Controller } from '@hotwired/stimulus'
import { connectStreamSource, disconnectStreamSource, renderStreamMessage } from '@hotwired/turbo'
import { TeritorioCluster } from '@teritorio/maplibre-gl-teritorio-cluster'
import {
  fillClusterMarker,
  fillDestinationMarker,
  geojsonClusterSourceOptions,
  teritorioClusterOptions
} from 'maplibre/destination_markers'
import { pickLayers, resolveMapStyle, styleForBaseLayer, basesNeedStyleSwitch, applyOverlays } from 'maplibre/raster_layers'
import { OverlayLayersToggleIControl } from 'maplibre/overlay_layers_toggle_control'
import { GeocoderIControl, createFocusGeocoderElement } from 'maplibre/geocoder_control'
import { disableMapPitchAndRotation } from 'maplibre/map_interactions'
import { DeclusterViewportIControl } from 'maplibre/decluster_viewport_control'
import { attachMapToContainer, bindTurboMapHost, detachMapFromContainer, getMaplibre } from 'maplibre/turbo_map_host'
import { bindMapViewHash, parseMapViewHash, parseStopFocusHash } from 'lib/map_view_hash'
import { showToast } from 'lib/toast'
document.addEventListener('turbo:before-stream-render', (event) => {
  const stream = event.detail.newStream
  const action = stream.getAttribute('action')
  if (action !== 'refresh_vehicle' && action !== 'refresh_stop') return
  event.preventDefault()
  const el = document.querySelector('[data-controller~="v2--operation-show"]')
  const controller = el && window.Stimulus?.getControllerForElementAndIdentifier(el, 'v2--operation-show')
  if (!controller) return
  if (action === 'refresh_vehicle') {
    controller._applyVehiclePosition(
      stream.getAttribute('data-operation-route-id'),
      stream.getAttribute('data-lng'),
      stream.getAttribute('data-lat'),
      stream.getAttribute('data-accuracy')
    )
    return
  }
  const template = stream.querySelector('template')
  const raw = template && template.content.textContent
  if (!raw || !raw.trim()) return
  controller._applyStopStatus(JSON.parse(raw))
})

const OPACITY_MIN = 0.4
const OPACITY_MAX = 1
const OPERATION_LINES_LAYER_ID = 'operation-lines'
const OPERATION_POSITIONS_SOURCE_ID = 'operation-positions'
const OPERATION_POSITIONS_LAYER_ID = 'operation-position-lines'
const OPERATION_STOPS_SOURCE_ID = 'operation-stops'
const OPERATION_STOPS_LAYER_ID = 'operation-stops-clusters'
const OPERATION_STOPS_OPEN_SOURCE_ID = 'operation-stops-open'
const OPERATION_STOPS_OPEN_LAYER_ID = 'operation-stops-open-markers'
const PHASE_COLORS = {
  delivered: '#1f9d55',
  failed: '#d64545',
  exception: '#7c3aed',
  current: '#25417c',
  late: '#f59e0b',
  upcoming: '#9ca3af'
}

export default class extends Controller {
  static targets = ['map', 'list', 'more', 'stopQuery', 'nameLabel', 'nameInput', 'refLabel', 'refInput', 'body', 'mobilePane', 'detailBackdrop']
  static values = { mapUrl: String, searchUrl: String, positionsUrl: String, pastDateConfirm: String, deliveryNotesUiUrl: String }

  connect () {
    this.selectedRouteId = null
    this._hiddenRouteIds = new Set()
    this._excludedRouteIds = new Set()
    this._vehicleLngLats = new Map()
    this._vehicleAccuracy = new Map()
    this.positionsGeojson = { type: 'FeatureCollection', features: [] }
    this.phase = 'all'
    this.query = ''
    this._restorePersistedRouteSelection()
    this._beforeMorph = (event) => this._keepLiveState(event)
    document.addEventListener('turbo:before-morph-element', this._beforeMorph, true)
    this._mapHost = bindTurboMapHost({
      teardown: () => this._teardownMap(),
      getContainer: () => this.hasMapTarget ? this.mapTarget : null,
      protectFromMorph: true,
      onMorph: () => this._refreshLive()
    })
    this._bindTours()
    this._bindListScroll()
    this._bindDeliveryNotesModalOpen()
    const open = this.element.querySelector('details.operation-tour[open]')
    if (open) this._focusRoute(open)
    this._syncRouteSelectionUi()
    this._focusStopFromHash()
    this._loadMap()
  }

  // Deep-link from destination/visit related lists: /operations/:id#stop-:id
  _focusStopFromHash () {
    const stopId = parseStopFocusHash()
    if (!stopId) return
    this._revealStopRoute(stopId)
    this._showStopInPanels(stopId)
  }

  _revealStopRoute (stopId) {
    const row = this.element.querySelector(`#stop-${stopId}`) ||
      this.element.querySelector(`.operation-stop-row[data-stop-id="${stopId}"]`)
    if (!row) return
    const tour = row.closest('details.operation-tour')
    const routeId = tour && String(tour.dataset.routeId || '')
    if (!routeId) return
    let changed = false
    if (this._excludedRouteIds?.has(routeId)) {
      this._excludedRouteIds.delete(routeId)
      changed = true
    }
    if (this._hiddenRouteIds?.has(routeId)) {
      this._hiddenRouteIds.delete(routeId)
      changed = true
    }
    if (!changed) return
    this._routeCheckboxes().forEach((box) => {
      if (String(box.value) === routeId) box.checked = true
    })
    this._applyExcludedRoutes()
    this._persistRouteSelection()
    this._syncRouteSelectorLabel(this._routeCheckboxes().length - (this._excludedRouteIds?.size || 0))
    this._applyRouteVisibility()
  }

  editName (event) {
    event.preventDefault()
    this.nameLabelTarget.classList.add('d-none')
    event.currentTarget.classList.add('d-none')
    this.nameInputTarget.classList.remove('d-none')
    this.nameInputTarget.focus()
  }

  saveNameOnEnter (event) {
    if (event.key !== 'Enter') return
    event.preventDefault()
    this.saveName(event)
  }

  saveName (event) {
    this._saveField(event.currentTarget, 'name', (data) => {
      if (!data || !data.name) return
      this.nameLabelTarget.textContent = data.name
      this.nameLabelTarget.classList.remove('d-none')
      this.nameInputTarget.classList.add('d-none')
      this.nameInputTarget.previousElementSibling.classList.remove('d-none')
    })
  }

  editRef (event) {
    event.preventDefault()
    if (!this.hasRefLabelTarget || !this.hasRefInputTarget) return
    this.refLabelTarget.classList.add('d-none')
    event.currentTarget.classList.add('d-none')
    this.refInputTarget.classList.remove('d-none')
    this.refInputTarget.focus()
  }

  saveRefOnEnter (event) {
    if (event.key !== 'Enter') return
    event.preventDefault()
    this.saveRef(event)
  }

  saveRef (event) {
    this._saveField(event.currentTarget, 'ref', (data) => {
      if (!data || !('ref' in data)) return
      const value = (data.ref || '').trim()
      const placeholder = this.refInputTarget.getAttribute('placeholder') || ''
      this.refLabelTarget.textContent = value || placeholder
      this.refLabelTarget.classList.toggle('is-placeholder', !value)
      this.refLabelTarget.classList.remove('d-none')
      this.refInputTarget.classList.add('d-none')
      this.refInputTarget.previousElementSibling.classList.remove('d-none')
    })
  }

  saveDate (event) {
    const input = event.currentTarget
    const previous = input.defaultValue
    // Leaving a past date is irreversible (server rejects past dates on update).
    if (this._isPastDate(previous) && this.hasPastDateConfirmValue) {
      if (!window.confirm(this.pastDateConfirmValue)) {
        input.value = previous
        return
      }
    }
    this._saveField(input, 'date', (data) => {
      if (data && data.date) input.defaultValue = data.date
    })
  }

  _isPastDate (value) {
    if (!value) return false
    const parts = String(value).split('-').map(Number)
    if (parts.length < 3 || parts.some((n) => Number.isNaN(n))) return false
    const date = new Date(parts[0], parts[1] - 1, parts[2])
    const today = new Date()
    today.setHours(0, 0, 0, 0)
    return date < today
  }

  async _saveField (input, key, done) {
    const token = input.form.querySelector('[name=authenticity_token]').value
    const body = new URLSearchParams()
    body.append('_method', 'patch')
    body.append('authenticity_token', token)
    body.append(`operation[${key}]`, input.value)
    const response = await fetch(input.form.action, {
      method: 'POST',
      headers: { Accept: 'application/json' },
      body
    })
    const data = await response.json()
    if (!response.ok) {
      if (data && data.error) showToast({ message: data.error, className: 'warning' })
      if (key === 'date') input.value = input.defaultValue
      return
    }
    done(data)
  }

  _bindTours () {
    this.element.addEventListener('exclusive-accordion:open', (event) => {
      const details = event.target
      if (!details.classList || !details.classList.contains('operation-tour')) return
      this._focusRoute(details)
      this._applyFilters()
    })
    this.element.addEventListener('exclusive-accordion:close-all', () => {
      this.selectedRouteId = null
      this._paint()
      this._addVehicleMarker()
    })
  }

  filterPhase (event) {
    this.phase = event.currentTarget.dataset.phase || 'all'
    this.element.querySelectorAll('.operation-chip').forEach((chip) => {
      chip.classList.toggle('is-active', chip === event.currentTarget)
    })
    this._applyFilters()
  }

  filterQuery (event) {
    this.query = event.currentTarget.value.trim().toLowerCase()
    this._applyFilters()
  }

  _applyFilters () {
    this.element.querySelectorAll('details.operation-tour .operation-stop-row').forEach((row) => {
      const phase = row.dataset.phase
      const label = (row.dataset.label || row.textContent || '').toLowerCase()
      row.classList.toggle('is-hidden', !this._matchesStopFilter(phase, label))
    })
    this._syncStopClusters()
  }

  // Same rules for the stop list and map markers (depots always stay visible).
  _matchesStopFilter (phase, label) {
    const phaseOk = this.phase === 'all' || phase === 'depot' || phase === this.phase
    const queryOk = !this.query || String(label || '').toLowerCase().includes(this.query)
    return phaseOk && queryOk
  }

  _focusRoute (details) {
    const routeId = details.dataset.routeId
    this.selectedRouteId = routeId
    this._paint()
    this._addVehicleMarker()
    this._scheduleVehicleAccuracySync()
  }

  async selectDepot (event) {
    if (event.target.closest('a, button')) return
    const row = event.currentTarget
    if (!row.dataset.url) return
    this.element.querySelectorAll('.operation-stop-row.is-selected').forEach((item) => item.classList.remove('is-selected'))
    row.classList.add('is-selected')
    this._openDetail()
    const body = document.getElementById('operation-detail-body')
    const response = await fetch(row.dataset.url, { headers: { Accept: 'text/html' } })
    if (response.ok && body) {
      const doc = new DOMParser().parseFromString(await response.text(), 'text/html')
      const fiche = doc.querySelector('.operation-stop-detail')
      if (fiche) body.replaceChildren(fiche)
    }
    this._centerMap(row)
  }

  _openDetail () {
    const panel = document.getElementById('operation-detail')
    if (panel) panel.classList.add('is-open')
    if (this.hasDetailBackdropTarget) this.detailBackdropTarget.classList.add('is-visible')
    this._compactAttribution()
  }

  setMobilePane (event) {
    const pane = event.currentTarget.dataset.pane
    if (!pane || !this.hasBodyTarget) return
    this.bodyTarget.classList.toggle('is-mobile-pane-list', pane === 'list')
    this.bodyTarget.classList.toggle('is-mobile-pane-map', pane === 'map')
    this.mobilePaneTargets.forEach((button) => {
      const active = button.dataset.pane === pane
      button.classList.toggle('btn-primary', active)
      button.classList.toggle('btn-outline-secondary', !active)
      button.setAttribute('aria-selected', active ? 'true' : 'false')
    })
    requestAnimationFrame(() => this._resizeMap())
  }

  // Collapse the OSM attribution when the right panel steals map width.
  _compactAttribution () {
    const attrib = this.mapTarget?.querySelector('.maplibregl-ctrl-attrib.maplibregl-compact-show')
    if (!attrib) return
    attrib.classList.remove('maplibregl-compact-show')
    attrib.setAttribute('open', '')
  }

  _centerRow (row) {
    const lng = parseFloat(row.dataset.lng)
    const lat = parseFloat(row.dataset.lat)
    if (!Number.isFinite(lng) || !Number.isFinite(lat)) return
    this._pendingCenter = { lng, lat, stopId: row.dataset.stopId }
    requestAnimationFrame(() => {
      this._flyToStop(this._pendingCenter)
      this._resizeMap()
    })
  }

  async selectStop (event) {
    if (event.target.closest('a, button')) return
    const row = event.currentTarget
    if (!row.dataset.stopId) return
    this.element.querySelectorAll('.operation-stop-row.is-selected').forEach((item) => item.classList.remove('is-selected'))
    row.classList.add('is-selected')
    this._openDetail()
    const body = document.getElementById('operation-detail-body')
    const response = await fetch(row.dataset.url, { headers: { Accept: 'text/html' } })
    if (response.ok && body) {
      const doc = new DOMParser().parseFromString(await response.text(), 'text/html')
      const fiche = doc.querySelector('.operation-stop-detail')
      if (fiche) body.replaceChildren(fiche)
    }
    this._centerRow(row)
  }

  closeDetail () {
    const panel = document.getElementById('operation-detail')
    if (panel) panel.classList.remove('is-open')
    if (this.hasDetailBackdropTarget) this.detailBackdropTarget.classList.remove('is-visible')
    this.element.querySelectorAll('.operation-stop-row.is-selected').forEach((item) => item.classList.remove('is-selected'))
    this._activeStopId = null
    this._clearStatusPositionMarker()
    this._paintActiveStop()
    this._resizeMap()
  }

  _bindSidebar () {
    const sidebar = this.element.querySelector('.destinations-sidebar')
    this.element.addEventListener('click', (event) => {
      if (event.target.closest('.destinations-sidebar-toggle')) {
        sidebar?.classList.add('slide-panel--collapsed')
        this._resizeMap()
      } else if (event.target.closest('.destinations-sidebar-expand')) {
        sidebar?.classList.remove('slide-panel--collapsed')
        this._resizeMap()
      }
    })
  }

  _resizeMap () {
    window.setTimeout(() => { if (this.map) this.map.resize() }, 240)
  }

  scrollListTop () {
    this._listScroller()?.scrollTo({ top: 0, behavior: 'smooth' })
  }

  _listScroller () {
    return this.element.querySelector('.operation-list-body')
  }

  _bindListScroll () {
    const list = this._listScroller()
    if (!list) return
    this._onListScroll = () => {
      const button = this.element.querySelector('.operation-scroll-top')
      if (button) button.classList.toggle('is-visible', list.scrollTop > 0)
    }
    list.addEventListener('scroll', this._onListScroll, { passive: true })
  }

  disconnect () {
    const list = this._listScroller()
    if (list && this._onListScroll) list.removeEventListener('scroll', this._onListScroll)
    document.removeEventListener('turbo:before-morph-element', this._beforeMorph, true)
    if (this._onDeliveryNotesOpenClick) {
      this.element.removeEventListener('click', this._onDeliveryNotesOpenClick, true)
      this._onDeliveryNotesOpenClick = null
    }
    if (this._geojsonTimer) window.clearTimeout(this._geojsonTimer)
    if (this._mapHost) {
      this._mapHost.disconnect()
      this._mapHost = null
    } else {
      this._teardownMap()
    }
  }

  _teardownMap () {
    this._clearStopMarkers()
    this._clearStatusPositionMarker()
    if (this._geocoderControl && typeof this._geocoderControl.clearFocusMarker === 'function') {
      this._geocoderControl.clearFocusMarker()
    }
    this._geocoderControl = null
    if (this.map && this._onVehicleAccuracyZoom) {
      try {
        this.map.off('zoom', this._onVehicleAccuracyZoom)
        this.map.off('move', this._onVehicleAccuracyZoom)
      } catch (_) { /* ignore */ }
      this._onVehicleAccuracyZoom = null
    }
    if (this._vehicleMarker) {
      this._vehicleMarker.remove()
      this._vehicleMarker = null
    }
    this._vehicleAccuracyEl = null
    this._vehicleAccuracyRadius = null
    if (this._unbindMapViewHash) {
      this._unbindMapViewHash()
      this._unbindMapViewHash = null
    }
    if (this.map && this._onMapMoveEnd) {
      try { this.map.off('moveend', this._onMapMoveEnd) } catch (_) { /* ignore */ }
    }
    detachMapFromContainer(this.hasMapTarget ? this.mapTarget : null)
    this.map = null
  }

  _keepLiveState (event) {
    const current = event.target
    const next = event.detail && event.detail.newElement
    if (!(current instanceof Element) || !next) return
    if (current.classList.contains('operation-tour')) next.open = current.open
    if (current.classList.contains('operation-stop-row') || current.classList.contains('operation-depot-row')) {
      next.classList.toggle('is-selected', current.classList.contains('is-selected'))
    }
    if (current.classList.contains('operation-chip')) {
      next.classList.toggle('is-active', current.classList.contains('is-active'))
    }
    if (current.matches('.operation-route-selector-option input[type="checkbox"]')) {
      // Server HTML always ships checked:true; keep the live selector across demo ticks.
      next.checked = current.checked
    }
    if (current.matches('.operation-route-toolbar input[type="search"]')) {
      next.value = current.value
    }
    if (current.id === 'operation-detail') {
      next.className = current.className
      next.innerHTML = current.innerHTML
    }
  }

  _refreshLive () {
    const open = this.element.querySelector('details.operation-tour[open]')
    if (open) this._focusRoute(open)
    this._syncRouteSelectionUi()
    this._applyFilters()
    this._recolorMarkers()
    this._reloadSelectedFiche()
  }

  _recolorMarkers () {
    const phases = new Map()
    this.element.querySelectorAll('.operation-stop-row').forEach((row) => {
      if (row.dataset.stopId) phases.set(row.dataset.stopId, row.dataset.phase)
    })
    ;(this.geojson?.features || []).forEach((feature) => {
      const stopId = feature.properties && feature.properties.operation_stop_id
      const phase = stopId != null && phases.get(String(stopId))
      if (phase && feature.properties) {
        feature.properties.phase = phase
        const treated = phase === 'delivered' || phase === 'failed' || phase === 'exception'
        feature.properties.treated = treated
        feature.properties.opacity = treated ? OPACITY_MIN : OPACITY_MAX
      }
    })
    this._syncStopClusters()
  }

  _paintMarker (element, phase) {
    const color = PHASE_COLORS[phase]
    if (color) element.style.setProperty('--dm-flat', color)
  }

  _refreshGeojson () {
    if (this._geojsonTimer) window.clearTimeout(this._geojsonTimer)
    this._geojsonTimer = window.setTimeout(() => this._fetchGeojson(), 200)
  }

  async _fetchGeojson () {
    this._geojsonTimer = null
    if (!this.map || !this.map.getSource('operation')) {
      this._geojsonStale = true
      return
    }
    const response = await fetch(this.mapUrlValue, { cache: 'no-store', headers: { Accept: 'application/json' } })
    if (!response.ok) return
    this.geojson = await response.json()
    this._geojsonStale = false
    this._splitPositionsFromGeojson()
    this._hydrateVehiclePointsFromGeojson()
    this.map.getSource('operation').setData(this.geojson)
    this._syncPositionsSource()
    this._syncStopClusters()
    this._addVehicleMarker()
    this._applyRouteVisibility()
    this._paint()
    this._syncVehicleButtons()
  }

  async _reloadSelectedFiche () {
    const row = this.element.querySelector('.operation-stop-row.is-selected')
    const body = document.getElementById('operation-detail-body')
    if (!row || !row.dataset.url || !body) return
    const response = await fetch(row.dataset.url, { headers: { Accept: 'text/html' } })
    if (!response.ok) return
    const doc = new DOMParser().parseFromString(await response.text(), 'text/html')
    const fiche = doc.querySelector('.operation-stop-detail')
    if (fiche) body.replaceChildren(fiche)
  }

  async openMedia (event) {
    event.preventDefault()
    event.stopPropagation()
    const link = event.currentTarget
    const url = new URL(link.href, window.location.origin)
    url.searchParams.set('modal', '1')
    const response = await fetch(url, { headers: { Accept: 'text/html' } })
    if (!response.ok) return
    let host = document.getElementById('operation-media-host')
    if (!host) {
      host = document.createElement('div')
      host.id = 'operation-media-host'
      document.body.appendChild(host)
    }
    host.innerHTML = await response.text()
    const modal = host.querySelector('.modal')
    if (!modal || !window.bootstrap?.Modal) return
    this._bindMediaModal(modal)
    window.bootstrap.Modal.getOrCreateInstance(modal).show()
  }

  _bindMediaModal (modal) {
    if (modal.dataset.mediaBound) return
    modal.dataset.mediaBound = '1'
    const track = modal.querySelector('[data-media-track]')
    const prev = modal.querySelector('[data-media-prev]')
    const next = modal.querySelector('[data-media-next]')
    const step = (direction) => {
      if (!track) return
      const card = track.querySelector('[data-media-group]')
      if (!card) return
      const gap = parseFloat(getComputedStyle(track).columnGap || getComputedStyle(track).gap) || 12
      const delta = card.getBoundingClientRect().width + gap
      const max = track.scrollWidth - track.clientWidth
      if (direction > 0 && track.scrollLeft >= max - 4) track.scrollTo({ left: 0, behavior: 'smooth' })
      else if (direction < 0 && track.scrollLeft <= 4) track.scrollTo({ left: max, behavior: 'smooth' })
      else track.scrollBy({ left: direction * delta, behavior: 'smooth' })
    }
    prev?.addEventListener('click', () => step(-1))
    next?.addEventListener('click', () => step(1))
  }

  centerStop (event) {
    const button = event.currentTarget
    const lng = parseFloat(button.dataset.lng)
    const lat = parseFloat(button.dataset.lat)
    if (!Number.isFinite(lng) || !Number.isFinite(lat)) return
    const opensForm = button.dataset.turboFrame === 'form_sidebar'
    this._pendingCenter = { lng, lat, stopId: button.dataset.stopId }
    this._clearStatusPositionMarker()
    this._flyToStop(this._pendingCenter)
    if (!opensForm) return
    const refresh = () => this._flyToStop(this._pendingCenter)
    document.addEventListener('turbo:frame-load', function onFrame (frameEvent) {
      if (!frameEvent.target || frameEvent.target.id !== 'form_sidebar') return
      document.removeEventListener('turbo:frame-load', onFrame)
      window.setTimeout(refresh, 260)
    })
  }

  // Timeline GPS pin: fly to the status fix and pulse a focus marker on that exact point.
  centerStatusPosition (event) {
    event.preventDefault()
    event.stopPropagation()
    const button = event.currentTarget
    const lng = parseFloat(button.dataset.lng)
    const lat = parseFloat(button.dataset.lat)
    if (!Number.isFinite(lng) || !Number.isFinite(lat)) return
    if (button.dataset.stopId) {
      this._activeStopId = button.dataset.stopId
      this._paintActiveStop()
      this._syncStopClusters()
    }
    this._showStatusPositionMarker([lng, lat])
    if (!this.map) return
    if (this._geocoderControl && typeof this._geocoderControl.clearFocusMarker === 'function') {
      this._geocoderControl.clearFocusMarker()
    }
    if (this.hasBodyTarget) this.setMobilePane({ currentTarget: { dataset: { pane: 'map' } } })
    const zoom = Math.max(this.map.getZoom(), 16)
    this._clearMapPadding()
    this.map.flyTo({ center: [lng, lat], zoom, padding: this._mapPadding(), duration: 500 })
  }

  _showStatusPositionMarker (lngLat) {
    this._clearStatusPositionMarker()
    const maplibregl = window.maplibregl || getMaplibre()
    if (!maplibregl || !this.map) return
    const el = createFocusGeocoderElement()
    el.classList.add('operation-status-position-marker')
    this._statusPositionMarker = new maplibregl.Marker({ element: el, anchor: 'center' })
      .setLngLat(lngLat)
      .addTo(this.map)
  }

  _clearStatusPositionMarker () {
    if (!this._statusPositionMarker) return
    try { this._statusPositionMarker.remove() } catch (_) { /* ignore */ }
    this._statusPositionMarker = null
  }

  toggleRoute (event) {
    event.preventDefault()
    event.stopPropagation()
    const button = event.currentTarget
    const route = button.closest('li.route')
    const stops = route.querySelector('ul.stops')
    const icon = button.querySelector('i')
    const hidden = !stops.classList.contains('d-none')
    stops.classList.toggle('d-none', hidden)
    icon.classList.toggle('fa-eye', !hidden)
    icon.classList.toggle('fa-eye-slash', hidden)
    this._hiddenRouteIds = this._hiddenRouteIds || new Set()
    const id = String(route.dataset.routeId)
    if (hidden) this._hiddenRouteIds.add(id)
    else this._hiddenRouteIds.delete(id)
    this._applyRouteVisibility()
  }

  selectRoute (event) {
    const row = event.target.closest('[data-route-id]')
    if (!row) return
    this.selectedRouteId = row.dataset.routeId
    this.element.querySelectorAll('li.route').forEach((item) => item.classList.toggle('is-selected', item === row))
    this._paint()
  }

  toggleSidebar (event) {
    event.preventDefault()
    const sidebar = this.element.querySelector('#edit-planning')
    if (sidebar) sidebar.classList.toggle('collapsed')
    if (this.map) this.map.resize()
  }

  async searchStops () {
    const q = this.hasStopQueryTarget ? this.stopQueryTarget.value : ''
    if (!q) return
    const url = new URL(this.searchUrlValue, window.location.origin)
    url.searchParams.set('q', q)
    const response = await fetch(url, { headers: { Accept: 'application/json' } })
    if (!response.ok) return
    const stops = await response.json()
    const box = this.element.querySelector('#operation-stop-results')
    if (!box) return
    box.innerHTML = stops.map((stop) => `<button type="button" class="list-group-item list-group-item-action" data-stop-id="${stop.id}" data-route-id="${stop.operation_route_id}">${stop.index} ${stop.label}</button>`).join('')
    box.querySelectorAll('button').forEach((button) => {
      button.addEventListener('click', () => {
        this.selectedRouteId = button.dataset.routeId
        const row = document.getElementById(`stop-${button.dataset.stopId}`)
        if (row) row.scrollIntoView({ block: 'center' })
        this._paint()
      })
    })
  }

  async loadMore (event) {
    event.preventDefault()
    const link = event.currentTarget
    const response = await fetch(link.href, { headers: { Accept: 'text/html' } })
    if (!response.ok) return
    const html = await response.text()
    link.insertAdjacentHTML('beforebegin', html)
    link.remove()
    this.applyRouteSelection()
    this._syncVehicleButtons()
  }

  filterRouteSelector (event) {
    this._routeSelectorFilter = event.currentTarget.value
    this._applyRouteSelectorFilter(this._routeSelectorFilter)
    this._persistRouteSelection()
  }

  clearRouteSelectorFilter (event) {
    event.preventDefault()
    event.stopPropagation()
    const input = this.element.querySelector('.operation-route-toolbar input[type="search"]')
    if (input) input.value = ''
    this._routeSelectorFilter = ''
    this._applyRouteSelectorFilter('')
    this._persistRouteSelection()
  }

  _applyRouteSelectorFilter (raw) {
    const query = (raw || '').trim().toLowerCase()
    this.element.querySelectorAll('.operation-route-selector-option').forEach((option) => {
      const label = option.dataset.filterLabel || ''
      option.hidden = query.length > 0 && !label.includes(query)
    })
    const clear = this.element.querySelector('.operation-route-selector-clear')
    if (clear) clear.classList.toggle('d-none', query.length === 0)
  }

  selectRoutes (event) {
    event.preventDefault()
    const mode = event.currentTarget.dataset.mode
    // An active search only toggles the tours still listed.
    this._routeCheckboxes().filter((box) => {
      const option = box.closest('.operation-route-selector-option')
      return !option || !option.hidden
    }).forEach((box) => {
      if (mode === 'all') box.checked = true
      else if (mode === 'clear') box.checked = false
      else box.checked = !box.checked
    })
    this.applyRouteSelection()
  }

  applyRouteSelection () {
    const boxes = this._routeCheckboxes()
    const excluded = new Set()
    boxes.forEach((box) => {
      if (!box.checked) excluded.add(String(box.value))
    })
    this._excludedRouteIds = excluded
    this._persistRouteSelection()
    this._applyExcludedRoutes()
    this._syncRouteSelectorLabel(boxes.length - excluded.size)
    this._applyRouteVisibility()
    this._addVehicleMarker()
  }

  _syncRouteSelectionUi () {
    const excluded = this._excludedRouteIds || new Set()
    this._routeCheckboxes().forEach((box) => {
      box.checked = !excluded.has(String(box.value))
    })
    const input = this.element.querySelector('.operation-route-toolbar input[type="search"]')
    if (input && this._routeSelectorFilter != null) {
      input.value = this._routeSelectorFilter
      this._applyRouteSelectorFilter(this._routeSelectorFilter)
    }
    this._applyExcludedRoutes()
    this._syncRouteSelectorLabel(this._routeCheckboxes().length - excluded.size)
    this._syncTraceButtons()
    this._applyRouteVisibility()
    this._addVehicleMarker()
  }

  _applyExcludedRoutes () {
    const excluded = this._excludedRouteIds || new Set()
    this.element.querySelectorAll('details.operation-tour').forEach((tour) => {
      tour.hidden = excluded.has(String(tour.dataset.routeId))
    })
    this.element.querySelectorAll('section.operation-group').forEach((section) => {
      const tours = [...section.querySelectorAll('details.operation-tour')]
      section.hidden = tours.length > 0 && tours.every((tour) => tour.hidden)
    })
  }

  _selectionStorageKey () {
    return `operation-route-selection:${window.location.pathname}`
  }

  _persistRouteSelection () {
    const input = this.element.querySelector('.operation-route-toolbar input[type="search"]')
    this._routeSelectorFilter = input ? input.value : (this._routeSelectorFilter || '')
    try {
      sessionStorage.setItem(this._selectionStorageKey(), JSON.stringify({
        excluded: [...(this._excludedRouteIds || [])],
        hidden: [...(this._hiddenRouteIds || [])],
        filter: this._routeSelectorFilter
      }))
    } catch (_) {}
  }

  _restorePersistedRouteSelection () {
    try {
      const raw = sessionStorage.getItem(this._selectionStorageKey())
      if (!raw) return
      const data = JSON.parse(raw)
      this._excludedRouteIds = new Set((data.excluded || []).map(String))
      this._hiddenRouteIds = new Set((data.hidden || []).map(String))
      this._routeSelectorFilter = data.filter || ''
    } catch (_) {}
  }

  async _loadMap () {
    const maplibregl = getMaplibre()
    if (!maplibregl || !this.hasMapTarget) return
    const response = await fetch(this.mapUrlValue, { cache: 'no-store', headers: { Accept: 'application/json' } })
    if (!response.ok) return
    this.geojson = await response.json()

    let params = {}
    try { params = JSON.parse(this.element.getAttribute('data-config') || '{}') } catch (e) { params = {} }
    this._mapParams = params

    const mapLayers = params.map_layers || {}
    const resolved = resolveMapStyle(mapLayers)
    const { style, baseLayerIds, overlayToggles } = resolved
    const fromHash = parseMapViewHash()
    this._mapViewFromHash = !!fromHash
    const center = fromHash ? fromHash.center : this._center()
    const zoom = fromHash ? fromHash.zoom : (params.map_zoom != null ? Number(params.map_zoom) : 12)

    const map = attachMapToContainer(this.mapTarget, {
      style,
      center,
      zoom,
      attributionControl: true,
      dragRotate: false,
      pitchWithRotate: false,
      touchPitch: false,
      maxPitch: 0,
      minPitch: 0,
      pitch: 0,
      bearing: 0
    })
    if (!map) return
    this.map = map
    this._unbindMapViewHash = bindMapViewHash(map)
    disableMapPitchAndRotation(this.map)
    this.map.on('style.load', () => disableMapPitchAndRotation(this.map))

    this._stopsDeclustered = false
    const tDecluster = (typeof I18n !== 'undefined' && I18n.t)
      ? I18n.t('destinations.index.map_decluster_viewport')
      : 'Déclusteriser la vue'
    const tRecluster = (typeof I18n !== 'undefined' && I18n.t)
      ? I18n.t('destinations.index.map_recluster_viewport')
      : 'Clusteriser la vue'
    this.map.addControl(new DeclusterViewportIControl({
      getDeclustered: () => !!this._stopsDeclustered,
      onToggle: (declustered) => {
        this._stopsDeclustered = declustered
        this._syncStopClusters()
      },
      titleDecluster: tDecluster,
      titleRecluster: tRecluster
    }), 'top-right')
    this._onMapMoveEnd = () => {
      if (this._stopsDeclustered) this._syncStopClusters()
    }
    this.map.on('moveend', this._onMapMoveEnd)
    this.map.addControl(new maplibregl.NavigationControl({ showCompass: false }), 'top-right')
    this.map.addControl(new maplibregl.ScaleControl({ maxWidth: 120, unit: 'metric' }), 'bottom-left')

    if (params.geocoder) {
      const placeholder = params.geocoder_placeholder ||
        ((typeof I18n !== 'undefined' && I18n.t) ? I18n.t('web.geocoder.search') : 'Search an address...')
      const emptyMsg = params.geocoder_empty ||
        ((typeof I18n !== 'undefined' && I18n.t) ? I18n.t('web.geocoder.empty_result') : 'No results found')
      const tooltip = params.geocoder_tooltip ||
        ((typeof I18n !== 'undefined' && I18n.t) ? I18n.t('web.geocoder.tooltip') : placeholder)
      const submitLabel = params.geocoder_submit ||
        ((typeof I18n !== 'undefined' && I18n.t) ? I18n.t('web.geocoder.submit_search') : 'Search')
      // Planning parity: keep geocoder pin until list/header/menu/detail interaction.
      this._geocoderControl = new GeocoderIControl(placeholder, emptyMsg, {
        tooltip,
        submitLabel,
        focusDismissSelectors: [
          '.operation-list',
          '.operation-header',
          '.operation-detail',
          '.operation-mobile-panes',
          '.menu-left'
        ],
        focusIgnoreSelectors: [
          '.operation-route-toolbar'
        ]
      })
      this.map.addControl(this._geocoderControl, 'top-right')
    }

    const { bases: basesOnly, overlays: overlayLayers } = pickLayers(mapLayers)
    this._mapOverlayLayers = overlayLayers
    this._overlayToggles = overlayToggles || []
    this._overlayVisibility = {}
    this._overlayToggles.forEach((t) => {
      this._overlayVisibility[t.layerId] = !!t.initialVisible
    })
    this._mapStyleMode = resolved.mode
    const useStyleSwitch = resolved.mode === 'vector' || basesNeedStyleSwitch(basesOnly)
    const baseSpecs = basesOnly.length > 1
      ? basesOnly.map((b, i) => ({
        layerId: baseLayerIds[i],
        name: b.name,
        key: b.key,
        url: b.url,
        vectorStyleUrl: b.vectorStyleUrl,
        attribution: b.attribution,
        selected: !!(b.default || (!basesOnly.some((x) => x.default) && i === 0))
      }))
      : []
    if (baseSpecs.length > 0 || this._overlayToggles.length > 0) {
      const layersTitle = params.map_layers_title || params.map_overlay_title || 'Layers'
      this.map.addControl(new OverlayLayersToggleIControl(this._overlayToggles, layersTitle, {
        bases: baseSpecs,
        baseSectionTitle: params.map_base_layers_title || '',
        overlaySectionTitle: params.map_overlay_title || '',
        onBaseChange: useStyleSwitch ? (spec) => this._switchBaseLayer(spec) : null
      }), 'top-right')
    }

    const onLoad = () => {
      this._mountOperationLayers()
      this._applyOverlays({ includeRaster: this._mapStyleMode === 'vector' })
      if (this._geojsonStale) this._refreshGeojson()
      if (this._pendingCenter) this._flyToStop(this._pendingCenter)
      else if (this._pendingLocateRouteId) this._locateRoute(this._pendingLocateRouteId)
      else if (this._pendingFitRouteId) this._fitRoute(this._pendingFitRouteId)
      else if (!this._mapViewFromHash) this._fit()
      this._syncVehicleButtons()
      this.map.resize()
    }
    // Inline / cached styles can emit load before we subscribe.
    if (this.map.isStyleLoaded()) onLoad()
    else this.map.once('load', onLoad)
  }

  _mountOperationLayers () {
    if (!this.map || this.map.getSource('operation')) return
    this._splitPositionsFromGeojson()
    this.map.addSource('operation', { type: 'geojson', data: this.geojson || { type: 'FeatureCollection', features: [] }, tolerance: 0 })
    this.map.addLayer({
      id: OPERATION_LINES_LAYER_ID,
      type: 'line',
      source: 'operation',
      filter: ['==', ['geometry-type'], 'LineString'],
      paint: {
        'line-color': ['coalesce', ['get', 'color'], '#3366cc'],
        'line-width': 3,
        'line-opacity': ['coalesce', ['get', 'opacity'], OPACITY_MAX]
      }
    })
    this.map.addSource(OPERATION_POSITIONS_SOURCE_ID, {
      type: 'geojson',
      data: this.positionsGeojson || { type: 'FeatureCollection', features: [] },
      tolerance: 0
    })
    this.map.addLayer({
      id: OPERATION_POSITIONS_LAYER_ID,
      type: 'line',
      source: OPERATION_POSITIONS_SOURCE_ID,
      paint: {
        'line-color': '#111111',
        'line-width': 4,
        'line-dasharray': [1.5, 1.5],
        'line-opacity': 1
      }
    })
    this._bindVehicleAccuracyZoom()
    this._hydrateVehiclePointsFromGeojson()
    this._syncStopClusters()
    this._addVehicleMarker()
    this._applyRouteVisibility()
    this._paint()
  }

  _bindVehicleAccuracyZoom () {
    if (!this.map || this._onVehicleAccuracyZoom) return
    this._onVehicleAccuracyZoom = () => this._syncVehicleAccuracySize()
    // flyTo fires zoom + move; keep the halo sized through the animation.
    this.map.on('zoom', this._onVehicleAccuracyZoom)
    this.map.on('move', this._onVehicleAccuracyZoom)
  }

  _scheduleVehicleAccuracySync () {
    this._syncVehicleAccuracySize()
    requestAnimationFrame(() => this._syncVehicleAccuracySize())
    if (!this.map) return
    this.map.once('moveend', () => this._syncVehicleAccuracySize())
    this.map.once('idle', () => this._syncVehicleAccuracySize())
  }

  _applyOverlays ({ includeRaster } = {}) {
    const overlays = this._mapOverlayLayers || []
    if (!overlays.length) return
    if (!includeRaster && !overlays.some((o) => o.vectorStyleUrl)) return
    this._syncOverlayVisibilityFromControl()
    applyOverlays(
      this.map,
      overlays,
      this._overlayVisibility,
      this._overlayToggles,
      { includeRaster: includeRaster !== false, beforeId: OPERATION_LINES_LAYER_ID }
    ).catch(() => { /* overlay style fetch failed */ })
  }

  _switchBaseLayer (spec) {
    if (!this.map || !spec) return
    const nextStyle = styleForBaseLayer(spec)
    if (!nextStyle) return
    this._syncOverlayVisibilityFromControl()
    this._clearStopMarkers()
    if (this._vehicleMarker) {
      this._vehicleMarker.remove()
      this._vehicleMarker = null
    }
    this._vehicleAccuracyEl = null
    this._vehicleAccuracyRadius = null
    const switchId = (this._baseSwitchId = (this._baseSwitchId || 0) + 1)
    const reattach = () => {
      if (switchId !== this._baseSwitchId || !this.map) return
      if (this.map.getSource('operation')) return
      this._mountOperationLayers()
      this._applyOverlays({ includeRaster: true })
    }
    this.map.once('style.load', reattach)
    this.map.setStyle(nextStyle, { diff: false })
    requestAnimationFrame(() => {
      if (this.map && this.map.isStyleLoaded()) reattach()
    })
    this.map.once('idle', reattach)
  }

  _syncOverlayVisibilityFromControl () {
    if (!this._overlayVisibility) this._overlayVisibility = {}
    const root = this.element.querySelector('.maplibre-overlay-toggles')
    if (!root) return
    root.querySelectorAll('input[type="checkbox"][id^="maplibre-layer-overlay-"]').forEach((cb) => {
      const idx = cb.id.replace('maplibre-layer-overlay-', '')
      if (idx === '' || Number.isNaN(Number(idx))) return
      this._overlayVisibility[`overlay-${idx}`] = !!cb.checked
    })
  }

  centerVehicle (event) {
    event.preventDefault()
    const routeId = event.currentTarget.dataset.routeId
    if (!routeId || !this._vehiclePosition(routeId)) return
    this._revealRoute(routeId)
    this._openRoute(routeId)
    // openItem is sync but keep selection/marker explicit so the halo is ready before flyTo.
    this.selectedRouteId = routeId
    this._addVehicleMarker()
    this._pendingLocateRouteId = routeId
    if (this.map && this.geojson) this._locateRoute(routeId)
  }

  centerRoute (event) {
    event.preventDefault()
    event.stopPropagation()
    const routeId = event.currentTarget.dataset.routeId
    if (!routeId) return
    const revealed = this._revealRoute(routeId)
    this._openRoute(routeId)
    this._pendingFitRouteId = routeId
    this._fitRoute(routeId, revealed)
  }

  openRouteSend (event) {
    event.preventDefault()
    event.stopPropagation()
    const button = event.currentTarget
    const modal = document.getElementById('operation-route-send')
    if (!modal || !window.bootstrap) return
    const channel = button.dataset.channel === 'sms' ? 'sms' : 'email'
    modal.querySelector('[data-route-send-channel]').value = channel
    const input = modal.querySelector('[data-route-send-input]')
    input.value = button.dataset.contact || ''
    input.name = `routes[${button.dataset.routeId}][${button.dataset.field}]`
    const flag = modal.querySelector('[data-route-send-flag]')
    flag.name = `routes[${button.dataset.routeId}][send]`
    flag.value = '1'
    modal.querySelector('[data-route-send-title]').textContent = modal.dataset[`${channel}Title`] || ''
    modal.querySelector('[data-route-send-label]').textContent = modal.dataset[`${channel}Label`] || ''
    modal.querySelector('[data-route-send-name]').textContent = button.dataset.vehicleName || ''
    modal.querySelector('[data-route-send-submit]').value = modal.dataset[`${channel}Submit`] || ''
    window.bootstrap.Modal.getOrCreateInstance(modal).show()
  }

  // Resolve relative mobile path to absolute long URL (no shortener).
  resolveMobileLink (event) {
    const link = event.currentTarget.querySelector('[data-mobile-url]')
    if (!link || link.dataset.resolved === 'true') return
    const endpoint = link.dataset.mobileUrl
    if (!endpoint) return
    fetch(endpoint, { headers: { Accept: 'application/json' } }).then((response) => {
      if (!response.ok) return null
      return response.json()
    }).then((data) => {
      if (!data || !data.url) return
      link.href = data.url
      link.dataset.resolved = 'true'
    }).catch(() => {})
  }

  toggleRouteTrace (event) {
    event.preventDefault()
    event.stopPropagation()
    const routeId = String(event.currentTarget.dataset.routeId || '')
    if (!routeId) return
    if (this._hiddenRouteIds.has(routeId)) this._hiddenRouteIds.delete(routeId)
    else this._hiddenRouteIds.add(routeId)
    this._persistRouteSelection()
    this._syncTraceButtons()
    this._applyRouteVisibility()
    this._addVehicleMarker()
  }

  toggleAllTraces (event) {
    event.preventDefault()
    const ids = this._traceRouteIds()
    const allHidden = ids.length > 0 && ids.every((id) => this._hiddenRouteIds.has(id))
    this._hiddenRouteIds = allHidden ? new Set() : new Set(ids)
    this._persistRouteSelection()
    this._syncTraceButtons()
    this._applyRouteVisibility()
    this._addVehicleMarker()
  }

  _revealRoute (routeId) {
    if (!this._hiddenRouteIds.delete(String(routeId))) return false
    this._syncTraceButtons()
    this._applyRouteVisibility()
    this._addVehicleMarker()
    return true
  }

  _traceRouteIds () {
    return [...this.element.querySelectorAll('[data-action*="toggleRouteTrace"]')].map((button) => String(button.dataset.routeId))
  }

  _syncTraceButtons () {
    const hidden = this._hiddenRouteIds
    this.element.querySelectorAll('[data-action*="toggleRouteTrace"]').forEach((button) => {
      this._paintEye(button, hidden.has(String(button.dataset.routeId)))
    })
    const all = this.element.querySelector('[data-action*="toggleAllTraces"]')
    if (!all) return
    const ids = this._traceRouteIds()
    this._paintEye(all, ids.length > 0 && ids.every((id) => hidden.has(id)))
  }

  _paintEye (button, hidden) {
    const icon = button.querySelector('i')
    if (icon) icon.className = hidden ? 'fa fa-eye-slash fa-fw' : 'fa fa-eye fa-fw'
    const label = hidden ? button.dataset.showLabel : button.dataset.hideLabel
    if (!label) return
    button.title = label
    button.setAttribute('aria-label', label)
  }

  _openRoute (routeId) {
    const details = this.element.querySelector(`details.operation-tour[data-route-id="${routeId}"]`)
    if (!details) return
    const host = this.element.querySelector('[data-controller~="exclusive-accordion"]')
    const accordion = host && this.application.getControllerForElementAndIdentifier(host, 'exclusive-accordion')
    if (accordion) {
      if (!accordion.isItemOpen(details)) accordion.openItem(details)
      else this._focusRoute(details)
      return
    }
    if (!details.open) details.open = true
    else this._focusRoute(details)
  }

  _locateRoute (routeId) {
    if (!this.map) return
    const position = this._vehiclePosition(routeId)
    if (!position) return
    const zoom = Math.max(this.map.getZoom(), 14)
    this._clearMapPadding()
    this.map.flyTo({ center: position, zoom, padding: this._mapPadding(), duration: 500 })
    this._scheduleVehicleAccuracySync()
  }

  _syncVehicleButtons () {
    if (!this.geojson) return
    this.element.querySelectorAll('[data-action*="centerVehicle"]').forEach((button) => {
      button.disabled = !this._vehiclePosition(button.dataset.routeId)
    })
  }

  _fit () {
    const coords = []
    ;(this.geojson.features || []).forEach((feature) => {
      if (!feature.geometry || feature.geometry.type !== 'LineString') return
      feature.geometry.coordinates.forEach((pair) => coords.push(pair))
    })
    if (!coords.length || !this.map) return
    const maplibregl = window.maplibregl
    const bounds = coords.reduce((box, pair) => box.extend(pair), new maplibregl.LngLatBounds(coords[0], coords[0]))
    this._clearMapPadding()
    this.map.fitBounds(bounds, { padding: this._mapPadding(), maxZoom: 14 })
  }

  _fitRoute (routeId, waitForIdle) {
    if (!this.map || !this.geojson) return
    const coords = []
    const push = (pair) => {
      if (!pair) return
      const lng = Number(pair[0])
      const lat = Number(pair[1])
      if (Number.isFinite(lng) && Number.isFinite(lat)) coords.push([lng, lat])
    }
    ;(this.geojson.features || []).forEach((feature) => {
      const geometry = feature.geometry
      if (!geometry) return
      const props = feature.properties || {}
      if (props.geometry_kind === 'positions') return
      if (routeId && String(props.operation_route_id) !== String(routeId)) return
      if (geometry.type === 'LineString') geometry.coordinates.forEach(push)
      else if (geometry.type === 'Point') push(geometry.coordinates)
    })
    if (!coords.length) return
    const maplibregl = window.maplibregl
    const bounds = coords.reduce((box, pair) => box.extend(pair), new maplibregl.LngLatBounds(coords[0], coords[0]))
    const apply = () => {
      if (done || !this.map) return
      done = true
      this.map.stop()
      this._clearMapPadding()
      this.map.fitBounds(bounds, { padding: this._mapPadding(), maxZoom: 15, duration: 500 })
    }
    let done = false
    // setFilter is still settling when the trace was just shown again.
    if (waitForIdle) {
      this.map.once('idle', apply)
      window.setTimeout(apply, 300)
    } else {
      apply()
    }
  }

  _vehiclePosition (routeId) {
    const id = String(routeId || this.selectedRouteId || '')
    if (!id) return null
    const remembered = this._vehicleLngLats && this._vehicleLngLats.get(id)
    if (remembered) return remembered
    const line = ((this.positionsGeojson && this.positionsGeojson.features) || []).find((feature) => {
      return feature.properties && String(feature.properties.operation_route_id) === id
    })
    const geometry = line && line.geometry
    if (!geometry || !geometry.coordinates) return null
    if (geometry.type === 'Point') return geometry.coordinates
    const coords = geometry.coordinates
    if (!coords.length) return null
    return coords[coords.length - 1]
  }

  _vehicleAccuracyMeters (routeId) {
    const id = String(routeId || this.selectedRouteId || '')
    if (!id || !this._vehicleAccuracy) return null
    const value = Number(this._vehicleAccuracy.get(id))
    return Number.isFinite(value) && value > 0 ? value : null
  }

  _hydrateVehiclePointsFromGeojson () {
    if (!this._vehicleLngLats) this._vehicleLngLats = new Map()
    if (!this._vehicleAccuracy) this._vehicleAccuracy = new Map()
    ;(this.geojson?.features || []).forEach((feature) => {
      const props = feature.properties || {}
      if (props.geometry_kind !== 'vehicle' || !feature.geometry || feature.geometry.type !== 'Point') return
      const id = String(props.operation_route_id)
      const coords = feature.geometry.coordinates
      if (!id || !coords || coords.length < 2) return
      this._vehicleLngLats.set(id, coords)
      const accuracy = Number(props.accuracy)
      if (Number.isFinite(accuracy) && accuracy > 0) this._vehicleAccuracy.set(id, accuracy)
    })
  }

  _applyVehiclePosition (routeId, lng, lat, accuracy) {
    const lngLat = [Number(lng), Number(lat)]
    if (!routeId || !Number.isFinite(lngLat[0]) || !Number.isFinite(lngLat[1])) return
    this._extendVehicleTrace(routeId, lngLat)
    if (!this._vehicleLngLats) this._vehicleLngLats = new Map()
    if (!this._vehicleAccuracy) this._vehicleAccuracy = new Map()
    const id = String(routeId)
    this._vehicleLngLats.set(id, lngLat)
    const meters = Number(accuracy)
    // Keep last known accuracy when a tick omits it (halo must keep tracking the pin).
    if (Number.isFinite(meters) && meters > 0) this._vehicleAccuracy.set(id, meters)
    this._syncVehicleButtons()
    if (String(this.selectedRouteId) !== id) return
    if (this._concealedRouteIds().has(id)) return
    this._setVehicleMarker(lngLat, this._vehicleAccuracyMeters(id))
  }

  _applyStopStatus (payload) {
    if (!payload || !payload.stop_id) return
    this._patchStopRow(payload)
    this._patchTourBoard(payload)
    this._rollUpBoard()
    this._paintStopPhase(payload.stop_id, payload.phase)
    this._applyFilters()
    const row = this.element.querySelector(`.operation-stop-row[data-stop-id="${payload.stop_id}"]`)
    if (row && row.classList.contains('is-selected')) this._reloadSelectedFiche()
    // First exportable stop: inject BL send button+modal and open it.
    if (payload.delivery_note_exportable) this._ensureDeliveryNoteSendUi()
  }

  _bindDeliveryNotesModalOpen () {
    this._onDeliveryNotesOpenClick = (event) => {
      const trigger = event.target.closest('[data-bs-target="#operation-send-delivery-notes"]')
      if (!trigger || trigger.disabled || !this.deliveryNotesUiUrlValue) return
      // Refresh modal contents before Bootstrap opens a stale snapshot.
      event.preventDefault()
      event.stopPropagation()
      this._refreshDeliveryNoteSendUi({ openModal: true })
    }
    this.element.addEventListener('click', this._onDeliveryNotesOpenClick, true)
  }

  _ensureDeliveryNoteSendUi () {
    if (this._deliveryNotesUiRequested || !this.deliveryNotesUiUrlValue) return
    this._deliveryNotesUiRequested = true
    this._refreshDeliveryNoteSendUi({ openModal: true }).then((ok) => {
      // Allow a later retry if the first live inject failed.
      if (!ok) this._deliveryNotesUiRequested = false
    })
  }

  async _refreshDeliveryNoteSendUi ({ openModal = false } = {}) {
    const url = this.deliveryNotesUiUrlValue
    if (!url) return false
    try {
      const res = await fetch(url, {
        headers: { Accept: 'text/vnd.turbo-stream.html' },
        credentials: 'same-origin'
      })
      if (!res.ok) return false
      const contentType = res.headers.get('Content-Type') || ''
      if (!contentType.includes('turbo-stream')) return false
      renderStreamMessage(await res.text())
      if (openModal) this._showDeliveryNotesModal()
      return true
    } catch (_err) {
      // Best-effort; a full reload still shows the button/modal.
      return false
    }
  }

  _showDeliveryNotesModal () {
    const modal = document.getElementById('operation-send-delivery-notes')
    if (!modal || !window.bootstrap?.Modal) return
    window.bootstrap.Modal.getOrCreateInstance(modal).show()
  }

  _patchStopRow (payload) {
    const row = this.element.querySelector(`#stop-${payload.stop_id}`)
    if (!row) return
    const kind = payload.kind || row.dataset.kind
    const store = kind === 'store'
    row.className = `operation-stop-row is-${payload.phase}${store ? ' operation-depot-row' : ''}${row.classList.contains('is-selected') ? ' is-selected' : ''}${row.classList.contains('is-hidden') ? ' is-hidden' : ''}`
    row.dataset.phase = payload.phase
    if (kind) row.dataset.kind = kind
    const glyph = row.querySelector('.operation-glyph')
    if (glyph) {
      if (store) {
        glyph.className = 'operation-glyph is-depot'
        glyph.innerHTML = '<i class="fa fa-house"></i>'
      } else {
        glyph.className = `operation-glyph is-${payload.phase}`
        if (payload.phase === 'delivered') glyph.innerHTML = '<i class="fa fa-check"></i>'
        else if (payload.phase === 'failed') glyph.textContent = '!'
        else if (payload.phase === 'exception') glyph.innerHTML = '<i class="fa fa-triangle-exclamation"></i>'
        else glyph.textContent = payload.index
      }
    }
    const legs = row.querySelectorAll('.operation-stop-clock-leg')
    this._setClockLeg(legs[0], payload.planned_arrival_clock, payload.actual_arrival_clock)
    this._setClockLeg(legs[1], payload.planned_departure_clock, payload.actual_departure_clock)
    const aside = row.querySelector('.operation-stop-aside')
    if (!aside) return
    aside.replaceChildren()
    ;(payload.asides || []).forEach((item) => {
      if (!item || !item.label) return
      const badge = document.createElement('span')
      badge.className = item.css || ''
      badge.textContent = item.label
      aside.appendChild(badge)
    })
  }

  _liveI18n () {
    if (this._i18n) return this._i18n
    try {
      this._i18n = JSON.parse(this.element.dataset.liveI18n || '{}')
    } catch (_err) {
      this._i18n = {}
    }
    return this._i18n
  }

  _setClockLeg (el, planned, actual) {
    if (!el) return
    el.replaceChildren()
    if (planned) el.appendChild(document.createTextNode(planned))
    if (actual) {
      const sep = document.createElement('span')
      sep.textContent = ' → '
      el.append(sep, document.createTextNode(actual))
    }
  }

  _patchTourBoard (payload) {
    const tour = this.element.querySelector(`#route-${payload.route_id}`)
    const board = payload.route
    if (!tour || !board) return
    ;['delivered', 'failed', 'exception', 'late', 'upcoming', 'current', 'total', 'delay'].forEach((key) => {
      if (board[key] != null) tour.dataset[key] = board[key]
    })
    // Always sync: clear dataset when board has no window_delay (nil), else 0 would stick.
    if (board.window_delay == null) delete tour.dataset.windowDelay
    else tour.dataset.windowDelay = board.window_delay
    if (board.units) {
      tour.dataset.units = JSON.stringify(board.units)
      this._paintQuantityStats(tour.querySelector('.operation-tour-stats'), board.units)
    }
    const progress = tour.querySelector('[data-tour-progress]')
    if (progress) {
      const treated = Number(board.delivered || 0) + Number(board.failed || 0)
      const total = Number(board.total || 0)
      let text = `${treated}/${total} ${this._liveI18n().stops || payload.stops_label || ''}`
      if (total > 0) text += ` · ${Math.round(100.0 * treated / total)}%`
      progress.textContent = text
    }
    this._paintSegments(tour.querySelector('.operation-tour-segments'), board)
  }

  _paintSegments (bar, counts) {
    if (!bar) return
    const total = Number(counts.total || 0)
    if (total <= 0) return
    const delivered = Number(counts.delivered || 0)
    const failed = Number(counts.failed || 0)
    const exception = Number(counts.exception || 0)
    const rest = Math.max(total - delivered - failed - exception, 0)
    const setWidth = (name, value) => {
      const span = bar.querySelector(`.${name}`)
      if (span) span.style.width = `${100.0 * value / total}%`
    }
    setWidth('is-delivered', delivered)
    setWidth('is-failed', failed)
    setWidth('is-exception', exception)
    setWidth('is-rest', rest)
  }

  _sumNullableDataset (tours, datasetKey) {
    let sum = 0
    let seen = false
    tours.forEach((tour) => {
      if (tour.dataset[datasetKey] == null) return
      seen = true
      sum += Number(tour.dataset[datasetKey])
    })
    return seen ? sum : null
  }

  _paintMinutesStat (statKey, value) {
    const el = this.element.querySelector(`[data-stat="${statKey}"]`)
    if (!el) return
    el.textContent = value == null ? '—' : `${value} min`
    el.closest('.operation-stat')?.classList.toggle('is-late', Number(value) > 0)
  }

  _rollUpBoard () {
    const totals = { delivered: 0, failed: 0, exception: 0, late: 0, upcoming: 0, current: 0, total: 0 }
    const unitTotals = {}
    const tours = Array.from(this.element.querySelectorAll('details.operation-tour'))
    tours.forEach((tour) => {
      Object.keys(totals).forEach((key) => {
        totals[key] += Number(tour.dataset[key] || 0)
      })
      let units = []
      try { units = JSON.parse(tour.dataset.units || '[]') } catch (_) { units = [] }
      ;(Array.isArray(units) ? units : []).forEach((unit) => {
        const id = String(unit.id)
        const bucket = unitTotals[id] || { id, delivery: 0, pickup: 0, delivered: 0, collected: 0 }
        bucket.delivery += Number(unit.delivery) || 0
        bucket.pickup += Number(unit.pickup) || 0
        bucket.delivered += Number(unit.delivered) || 0
        bucket.collected += Number(unit.collected) || 0
        unitTotals[id] = bucket
      })
    })
    const delay = this._sumNullableDataset(tours, 'delay')
    const windowDelay = this._sumNullableDataset(tours, 'windowDelay')
    const label = this.element.querySelector('[data-board-progress]')
    if (label) {
      const stopsWord = this._liveI18n().stops || (label.textContent.split(' ').pop()) || ''
      label.textContent = `${totals.delivered}/${totals.total} ${stopsWord}`
    }
    const stopsStat = this.element.querySelector('[data-stat="stops"]')
    if (stopsStat) stopsStat.textContent = `${totals.delivered + totals.failed + totals.exception}/${totals.total}`
    this._paintMinutesStat('delay', delay)
    this._paintMinutesStat('window-delay', windowDelay)
    this._paintQuantityStats(this.element.querySelector('.operation-stats'), Object.values(unitTotals))
    this.element.querySelectorAll('.operation-chip[data-phase]').forEach((chip) => {
      const phase = chip.dataset.phase
      const count = phase === 'all' ? totals.total : totals[phase]
      chip.textContent = chip.textContent.replace(/\d+\s*$/, String(count == null ? 0 : count))
    })
    this._paintSegments(this.element.querySelector('.operation-header-progress .operation-segments'), totals)
  }

  _paintQuantityStats (root, units) {
    if (!root || !units) return
    units.forEach((unit) => {
      const id = String(unit.id)
      const delivery = root.querySelector(`[data-quantity-unit="${CSS.escape(id)}"][data-quantity-kind="delivery"] [data-quantity-value]`)
      if (delivery) delivery.textContent = `${this._formatQuantity(unit.delivered)} / ${this._formatQuantity(unit.delivery)}`
      const pickup = root.querySelector(`[data-quantity-unit="${CSS.escape(id)}"][data-quantity-kind="pickup"] [data-quantity-value]`)
      if (pickup) pickup.textContent = `${this._formatQuantity(unit.collected)} / ${this._formatQuantity(unit.pickup)}`
    })
  }

  _formatQuantity (value) {
    const number = Number(value) || 0
    return Number.isInteger(number) ? String(number) : String(Math.round(number * 100) / 100)
  }

  _paintStopPhase (stopId, phase) {
    ;(this.geojson?.features || []).forEach((feature) => {
      if (!feature.properties || String(feature.properties.operation_stop_id) !== String(stopId)) return
      feature.properties.phase = phase
      const treated = phase === 'delivered' || phase === 'failed' || phase === 'exception'
      feature.properties.treated = treated
      feature.properties.opacity = treated ? OPACITY_MIN : OPACITY_MAX
    })
    const disc = document.querySelector(`[data-stop-id="${stopId}"]`)
    if (disc && PHASE_COLORS[phase]) disc.style.setProperty('--dm-flat', PHASE_COLORS[phase])
  }

  _splitPositionsFromGeojson () {
    if (!this.geojson) this.geojson = { type: 'FeatureCollection', features: [] }
    if (!this.positionsGeojson) this.positionsGeojson = { type: 'FeatureCollection', features: [] }
    const liveIds = new Set(this.positionsGeojson.features.map((feature) => String(feature.properties && feature.properties.operation_route_id)))
    const rest = []
    this.geojson.features.forEach((feature) => {
      const props = feature.properties || {}
      if (props.geometry_kind === 'positions') {
        if (!liveIds.has(String(props.operation_route_id))) this.positionsGeojson.features.push(feature)
        return
      }
      rest.push(feature)
    })
    this.geojson.features = rest
  }

  _syncPositionsSource () {
    const source = this.map && this.map.getSource(OPERATION_POSITIONS_SOURCE_ID)
    if (!source || !this.positionsGeojson) return
    source.setData({ type: 'FeatureCollection', features: this.positionsGeojson.features })
  }

  _extendVehicleTrace (routeId, lngLat) {
    if (!this.positionsGeojson) this.positionsGeojson = { type: 'FeatureCollection', features: [] }
    const id = String(routeId)
    const point = [lngLat[0], lngLat[1]]
    let feature = this.positionsGeojson.features.find((item) => {
      return item.properties && String(item.properties.operation_route_id) === id
    })
    if (!feature) {
      this.positionsGeojson.features.push({
        type: 'Feature',
        geometry: { type: 'LineString', coordinates: [point, point] },
        properties: { operation_route_id: Number(routeId) || routeId, geometry_kind: 'positions', color: '#111111' }
      })
    } else {
      const coords = feature.geometry && feature.geometry.coordinates
      if (!coords) return
      const last = coords[coords.length - 1]
      if (last && last[0] === point[0] && last[1] === point[1]) return
      coords.push(point)
    }
    this._syncPositionsSource()
  }

  _syncStopClusters () {
    if (!this.map || !this.map.getSource('operation') || !window.maplibregl) return
    const features = this._stopFeatures()
    let clustered = features
    let open = []
    if (this._stopsDeclustered) {
      const bounds = this.map.getBounds()
      clustered = []
      features.forEach((feature) => {
        const coords = feature.geometry && feature.geometry.coordinates
        const inside = coords && coords[0] >= bounds.getWest() && coords[0] <= bounds.getEast() && coords[1] >= bounds.getSouth() && coords[1] <= bounds.getNorth()
        if (inside) open.push(feature)
        else clustered.push(feature)
      })
    }
    this._setStopSource(OPERATION_STOPS_SOURCE_ID, clustered, true)
    this._setStopSource(OPERATION_STOPS_OPEN_SOURCE_ID, open, false)
    this._syncDepotMarkers()
    if (this.map.getLayer(OPERATION_STOPS_LAYER_ID)) return
    this._onStopFeatureClick = (event) => {
      if (this._stopCluster) this._stopCluster.resetSelectedFeature()
      if (this._stopOpenCluster) this._stopOpenCluster.resetSelectedFeature()
      const feature = event.detail && event.detail.selectedFeature
      const stopId = feature && feature.properties && feature.properties.operation_stop_id
      if (stopId) this._showStopInPanels(stopId)
    }
    this._stopCluster = this._createStopCluster(OPERATION_STOPS_LAYER_ID, OPERATION_STOPS_SOURCE_ID)
    this._stopCluster.addEventListener('feature-click', this._onStopFeatureClick)
    this.map.addLayer(this._stopCluster)
    this._stopOpenCluster = this._createStopCluster(OPERATION_STOPS_OPEN_LAYER_ID, OPERATION_STOPS_OPEN_SOURCE_ID)
    this._stopOpenCluster.addEventListener('feature-click', this._onStopFeatureClick)
    this.map.addLayer(this._stopOpenCluster)
  }

  _setStopSource (id, features, cluster) {
    const data = { type: 'FeatureCollection', features }
    if (!this.map.getSource(id)) {
      const spec = { type: 'geojson', data }
      if (cluster) Object.assign(spec, geojsonClusterSourceOptions())
      this.map.addSource(id, spec)
    } else {
      this.map.getSource(id).setData(data)
    }
  }

  _createStopCluster (id, sourceId) {
    const maplibregl = window.maplibregl
    return new TeritorioCluster(id, sourceId, teritorioClusterOptions({
      clusterRender (element, props) {
        fillClusterMarker(element, props)
      },
      markerRender: (element, _size, feature) => this._fillStopMarker(element, feature),
      pinMarkerRender (coords, offset) {
        const el = document.createElement('div')
        el.className = 'destinations-marker-pin-placeholder'
        const marker = new maplibregl.Marker({ element: el }).setLngLat(coords)
        if (offset) marker.setOffset(offset)
        return marker
      }
    }))
  }

  _stopFeatures () {
    const hidden = this._concealedRouteIds()
    const features = []
    ;(this.geojson?.features || []).forEach((feature) => {
      if (!feature.geometry || feature.geometry.type !== 'Point') return
      const props = feature.properties || {}
      if (props.geometry_kind === 'vehicle' || props.geometry_kind === 'positions') return
      if (props.kind === 'depot' || hidden.has(String(props.operation_route_id))) return
      if (!this._matchesStopFilter(props.phase, props.label)) return
      const id = props.operation_stop_id != null
        ? `stop-${props.operation_stop_id}`
        : `depot-${props.operation_route_id}-${props.depot_role || 'point'}`
      features.push({ ...feature, properties: { ...props, id } })
    })
    return features
  }

  _showStopInPanels (stopId) {
    const row = this.element.querySelector(`.operation-stop-row[data-stop-id="${stopId}"]`) ||
      this.element.querySelector(`#stop-${stopId}`)
    if (!row) return
    row.classList.remove('is-hidden')
    const tour = row.closest('details.operation-tour')
    if (tour) {
      const host = tour.closest('[data-controller~="exclusive-accordion"]')
      const accordion = host && window.Stimulus?.getControllerForElementAndIdentifier(host, 'exclusive-accordion')
      if (accordion) accordion.openItem(tour)
      else {
        tour.open = true
        this._focusRoute(tour)
      }
    }
    requestAnimationFrame(() => {
      row.scrollIntoView({ block: 'center', behavior: 'smooth' })
      row.click()
    })
  }

  _fillStopMarker (element, feature) {
    const props = (feature && feature.properties) || {}
    const phase = props.phase
    const stopId = props.operation_stop_id != null ? String(props.operation_stop_id) : ''
    const storeLike = props.kind === 'depot' || props.kind === 'store'
    // The outer node is the MapLibre marker: its transform is the position.
    element.replaceChildren()
    element.className = 'operation-stop-marker'
    const disc = document.createElement('div')
    fillDestinationMarker(disc, { name: props.label, anchored: true })
    if (stopId) disc.dataset.stopId = stopId
    if (props.kind === 'depot') {
      disc.classList.add('is-depot')
      this._paintDepotDisc(disc, [props.status])
    } else {
      if (storeLike) disc.classList.add('is-depot')
      disc.style.setProperty('--dm-flat', PHASE_COLORS[phase] || props.color || '#3366cc')
      if (phase) this._paintMarker(disc, phase)
    }
    disc.classList.toggle('destinations-marker--active', this._activeStopId != null && stopId === String(this._activeStopId))
    element.appendChild(disc)
  }

  _paintActiveStop () {
    const id = this._activeStopId != null ? String(this._activeStopId) : ''
    const root = this.hasMapTarget ? this.mapTarget : this.element.querySelector('#map')
    if (!root) return
    root.querySelectorAll('.destinations-marker').forEach((disc) => {
      disc.classList.toggle('destinations-marker--active', id !== '' && disc.dataset.stopId === id)
    })
  }

  _concealedRouteIds () {
    const ids = new Set()
    ;(this._hiddenRouteIds || new Set()).forEach((id) => ids.add(String(id)))
    ;(this._excludedRouteIds || new Set()).forEach((id) => ids.add(String(id)))
    return ids
  }

  _routeCheckboxes () {
    return [...this.element.querySelectorAll('.operation-route-selector-option input[type="checkbox"]')]
  }

  _syncRouteSelectorLabel (count) {
    const label = this.element.querySelector('[data-route-selector-label]')
    const root = this.element.querySelector('[data-route-selector]')
    if (!label || !root) return
    if (count === 0) label.textContent = root.dataset.noneLabel || ''
    else if (count === 1) label.textContent = `1 ${root.dataset.oneLabel || ''}`
    else label.textContent = `${count} ${root.dataset.manyLabel || ''}`
  }

  _applyRouteVisibility () {
    const hidden = [...this._concealedRouteIds()]
    this._syncStopClusters()
    if (!this.map || !this.map.getLayer(OPERATION_LINES_LAYER_ID)) return
    const line = ['==', ['geometry-type'], 'LineString']
    const filter = hidden.length
      ? ['all', line, ['!', ['in', ['to-string', ['get', 'operation_route_id']], ['literal', hidden]]]]
      : line
    this.map.setFilter(OPERATION_LINES_LAYER_ID, filter)
    if (this.map.getLayer(OPERATION_POSITIONS_LAYER_ID)) this.map.setFilter(OPERATION_POSITIONS_LAYER_ID, filter)
    this._paint()
  }

  _addVehicleMarker () {
    const last = this._vehiclePosition()
    if (!last || !this.selectedRouteId || this._concealedRouteIds().has(String(this.selectedRouteId))) {
      if (this._vehicleMarker) {
        this._vehicleMarker.remove()
        this._vehicleMarker = null
      }
      this._vehicleAccuracyEl = null
      this._vehicleAccuracyRadius = null
      return
    }
    this._setVehicleMarker(last, this._vehicleAccuracyMeters())
  }

  _setVehicleMarker (lngLat, accuracyMeters = null) {
    const maplibregl = window.maplibregl
    if (!maplibregl || !this.map) return
    this._bindVehicleAccuracyZoom()
    // Recreate when the pin was built without a halo (stale marker / older JS).
    if (this._vehicleMarker && !this._vehicleMarker.getElement()?.querySelector('.operation-vehicle-accuracy')) {
      this._vehicleMarker.remove()
      this._vehicleMarker = null
      this._vehicleAccuracyEl = null
    }
    if (this._vehicleMarker) {
      this._vehicleMarker.setLngLat(lngLat)
    } else {
      const wrap = document.createElement('div')
      wrap.className = 'operation-vehicle-pin-wrap'
      const halo = document.createElement('div')
      halo.className = 'operation-vehicle-accuracy'
      halo.setAttribute('aria-hidden', 'true')
      const pin = document.createElement('div')
      pin.className = 'operation-vehicle-pin'
      pin.innerHTML = '<i class="fa fa-truck"></i>'
      wrap.append(halo, pin)
      this._vehicleAccuracyEl = halo
      this._vehicleMarker = new maplibregl.Marker({ element: wrap, anchor: 'center' }).setLngLat(lngLat).addTo(this.map)
    }
    this._vehicleAccuracyEl = this._vehicleMarker.getElement()?.querySelector('.operation-vehicle-accuracy') || this._vehicleAccuracyEl
    const meters = Number(accuracyMeters)
    this._vehicleAccuracyRadius = Number.isFinite(meters) && meters > 0 ? meters : this._vehicleAccuracyMeters()
    this._syncVehicleAccuracySize()
  }

  _syncVehicleAccuracySize () {
    const el = this._vehicleAccuracyEl || this._vehicleMarker?.getElement()?.querySelector('.operation-vehicle-accuracy')
    if (!el || !this.map || !this._vehicleMarker) return
    this._vehicleAccuracyEl = el
    const meters = this._vehicleAccuracyRadius || this._vehicleAccuracyMeters()
    if (!Number.isFinite(meters) || meters <= 0) {
      el.hidden = true
      return
    }
    this._vehicleAccuracyRadius = meters
    const lat = this._vehicleMarker.getLngLat().lat
    const zoom = this.map.getZoom()
    if (!Number.isFinite(zoom)) return
    const metersPerPixel = (156543.03392 * Math.cos((lat * Math.PI) / 180)) / (2 ** zoom)
    const diameter = Math.max(2, (2 * meters) / metersPerPixel)
    el.hidden = false
    el.style.width = `${diameter}px`
    el.style.height = `${diameter}px`
  }

  // One map pin per physical depot; colour from every visible departure/return there.
  _syncDepotMarkers () {
    this._clearDepotMarkers()
    const maplibregl = window.maplibregl
    if (!maplibregl || !this.map) return
    const hidden = this._concealedRouteIds()
    const places = new Map()
    ;(this.geojson?.features || []).forEach((feature) => {
      const props = feature.properties || {}
      if (!feature.geometry || feature.geometry.type !== 'Point' || props.kind !== 'depot') return
      if (hidden.has(String(props.operation_route_id))) return
      const coords = feature.geometry.coordinates
      const key = `${Number(coords[0]).toFixed(5)},${Number(coords[1]).toFixed(5)}`
      const place = places.get(key) || { coords, label: props.label, statuses: [] }
      if (props.label) place.label = props.label
      place.statuses.push(props.status)
      places.set(key, place)
    })
    this._depotMarkers = [...places.values()].map((place) => {
      const el = document.createElement('div')
      el.className = 'operation-stop-marker'
      const disc = document.createElement('div')
      fillDestinationMarker(disc, { name: place.label, anchored: true })
      disc.classList.add('is-depot')
      this._paintDepotDisc(disc, place.statuses)
      el.appendChild(disc)
      return new maplibregl.Marker({ element: el, anchor: 'center' }).setLngLat(place.coords).addTo(this.map)
    })
  }

  // Solid colour when every leg shares a phase; otherwise a proportional conic pie.
  _paintDepotDisc (disc, statuses) {
    disc.classList.remove('is-returned')
    disc.style.removeProperty('--dm-flat')
    disc.style.removeProperty('background')
    const paint = this._depotStatusPaint(statuses)
    if (!paint) return
    if (paint.solid === 'delivered') {
      disc.classList.add('is-returned')
      return
    }
    if (paint.solid) {
      disc.style.setProperty('--dm-flat', PHASE_COLORS[paint.solid])
      return
    }
    disc.style.background = paint.conic
  }

  _depotPhaseFromStatus (status) {
    const code = String(status || '').toLowerCase()
    if (code === 'rejected' || code === 'undelivered') return 'failed'
    if (code === 'exception') return 'exception'
    if (code === 'delivered' || code === 'finished') return 'delivered'
    if (code === 'intransit' || code === 'atstore' || code === 'inprocessing' || code === 'started') return 'current'
    return 'upcoming'
  }

  _depotStatusPaint (statuses) {
    const order = ['failed', 'exception', 'late', 'current', 'upcoming', 'delivered']
    const counts = Object.fromEntries(order.map((phase) => [phase, 0]))
    ;(statuses || []).forEach((status) => {
      counts[this._depotPhaseFromStatus(status)] += 1
    })
    const total = order.reduce((sum, phase) => sum + counts[phase], 0)
    if (!total) return null
    const present = order.filter((phase) => counts[phase] > 0)
    if (present.length === 1) return { solid: present[0] }
    let cursor = 0
    const parts = present.map((phase) => {
      const start = (cursor / total) * 360
      cursor += counts[phase]
      const end = (cursor / total) * 360
      return `${PHASE_COLORS[phase]} ${start}deg ${end}deg`
    })
    return { conic: `conic-gradient(${parts.join(', ')})` }
  }

  _clearDepotMarkers () {
    ;(this._depotMarkers || []).forEach((marker) => marker.remove())
    this._depotMarkers = []
  }

  _clearStopMarkers () {
    this._clearDepotMarkers()
    if (this._onStopFeatureClick) {
      if (this._stopCluster) this._stopCluster.removeEventListener('feature-click', this._onStopFeatureClick)
      if (this._stopOpenCluster) this._stopOpenCluster.removeEventListener('feature-click', this._onStopFeatureClick)
    }
    ;[OPERATION_STOPS_OPEN_LAYER_ID, OPERATION_STOPS_LAYER_ID].forEach((id) => {
      if (this.map && this.map.getLayer(id)) this.map.removeLayer(id)
    })
    ;[OPERATION_STOPS_OPEN_SOURCE_ID, OPERATION_STOPS_SOURCE_ID].forEach((id) => {
      if (this.map && this.map.getSource(id)) this.map.removeSource(id)
    })
    this._stopCluster = null
    this._stopOpenCluster = null
    this._onStopFeatureClick = null
  }

  _flyToStop ({ lng, lat, stopId }) {
    if (!this.map) return
    if (this._geocoderControl && typeof this._geocoderControl.clearFocusMarker === 'function') {
      this._geocoderControl.clearFocusMarker()
    }
    this._clearStatusPositionMarker()
    this._activeStopId = stopId
    this._paintActiveStop()
    this._syncStopClusters()
    const zoom = Math.max(this.map.getZoom(), 14)
    this._clearMapPadding()
    this.map.flyTo({ center: [lng, lat], zoom, padding: this._mapPadding(), duration: 500 })
  }

  // List and detail are flex siblings of the map (not overlays). map.resize() already
  // shrinks the canvas — counting their widths as padding made fitBounds a no-op after
  // flyTo (MapLibre keeps flyTo padding and sums it with the next fitBounds padding).
  _mapPadding () {
    return { top: 48, bottom: 48, left: 48, right: 48 }
  }

  _clearMapPadding () {
    if (!this.map) return
    this.map.setPadding({ top: 0, right: 0, bottom: 0, left: 0 })
  }

  _center () {
    const point = (this.geojson?.features || []).find((feature) => feature.geometry && feature.geometry.type === 'Point')
    if (point) return point.geometry.coordinates
    const params = this._mapParams || {}
    const lng = parseFloat(params.map_lng)
    const lat = parseFloat(params.map_lat)
    if (Number.isFinite(lng) && Number.isFinite(lat)) return [lng, lat]
    return [2.3, 48.8]
  }

  _paint () {
    if (!this.map || !this.map.getLayer(OPERATION_LINES_LAYER_ID)) return
    const selected = this.selectedRouteId ? String(this.selectedRouteId) : ''
    const selectedWidth = selected
      ? ['case', ['==', ['to-string', ['get', 'operation_route_id']], selected], 6, 3]
      : 3
    this.map.setPaintProperty(OPERATION_LINES_LAYER_ID, 'line-width', selectedWidth)
    this.map.setPaintProperty(OPERATION_LINES_LAYER_ID, 'line-opacity', ['coalesce', ['get', 'opacity'], OPACITY_MAX])
    if (!this.map.getLayer(OPERATION_POSITIONS_LAYER_ID)) return
    this.map.setPaintProperty(
      OPERATION_POSITIONS_LAYER_ID,
      'line-width',
      selected ? ['case', ['==', ['to-string', ['get', 'operation_route_id']], selected], 5, 4] : 4
    )
  }
}

// Turbo Streams arrive on <turbo-cable-stream-source>. The v2 bundle loads Turbo
// without the turbo-rails Action Cable element, so this page registers it.
const cableSockets = new Map()

function cableSocket () {
  const url = `${location.protocol === 'https:' ? 'wss:' : 'ws:'}//${location.host}/cable`
  const existing = cableSockets.get(url)
  if (existing && existing.readyState <= WebSocket.OPEN) return existing
  const socket = new WebSocket(url, 'actioncable-v1-json')
  socket.pending = []
  socket.sources = new Map()
  socket.onmessage = (event) => {
    let data
    try { data = JSON.parse(event.data) } catch (error) { return }
    if (data.type === 'welcome') {
      socket.pending.splice(0).forEach((message) => socket.send(message))
      return
    }
    if (data.type === 'ping' || data.type === 'confirm_subscription' || data.type === 'reject_subscription') return
    const source = data.identifier && socket.sources.get(data.identifier)
    if (source && data.message) source.dispatchEvent(new MessageEvent('message', { data: data.message }))
  }
  cableSockets.set(url, socket)
  return socket
}

class TurboCableStreamSourceElement extends HTMLElement {
  connectedCallback () {
    connectStreamSource(this)
    const identifier = JSON.stringify({
      channel: this.getAttribute('channel') || 'Turbo::StreamsChannel',
      signed_stream_name: this.getAttribute('signed-stream-name')
    })
    this.cableIdentifier = identifier
    const socket = cableSocket()
    socket.sources.set(identifier, this)
    const command = JSON.stringify({ command: 'subscribe', identifier })
    if (socket.readyState === WebSocket.OPEN) socket.send(command)
    else socket.pending.push(command)
  }

  disconnectedCallback () {
    disconnectStreamSource(this)
    const socket = cableSockets.get(`${location.protocol === 'https:' ? 'wss:' : 'ws:'}//${location.host}/cable`)
    if (!socket || !this.cableIdentifier) return
    socket.sources.delete(this.cableIdentifier)
    const command = JSON.stringify({ command: 'unsubscribe', identifier: this.cableIdentifier })
    if (socket.readyState === WebSocket.OPEN) socket.send(command)
  }
}

if (!customElements.get('turbo-cable-stream-source')) {
  customElements.define('turbo-cable-stream-source', TurboCableStreamSourceElement)
}

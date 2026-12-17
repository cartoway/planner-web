// Copyright © Cartoway
// Keep in sync with bulk eye/lock/active route_ids in app/assets/javascripts/plannings.js
import assert from 'node:assert/strict'
import { describe, it } from 'node:test'

// Mirrors $('#planning li.route[data-route-id]') used for update_routes bulk actions.
function planningBulkActionRouteIds(documentLike) {
  return Array.from(documentLike.querySelectorAll('#planning li.route[data-route-id]')).map(function(el) {
    return el.getAttribute('data-route-id')
  })
}

// Mirrors the empty-ids early-return before update_routes AJAX.
function shouldSkipBulkAction(routeIds) {
  return !routeIds || routeIds.length === 0
}

function makeDoc(nodes) {
  return {
    querySelectorAll: function(sel) {
      if (sel !== '#planning li.route[data-route-id]') return []
      return nodes.filter(function(node) {
        return node.inPlanning && node.isRouteLi
      })
    }
  }
}

describe('planning bulk toggle route ids', () => {
  it('ignores filter-deselected tours that only exist in execution modals', () => {
    const nodes = [
      { inPlanning: true, isRouteLi: true, getAttribute: () => '11' },
      { inPlanning: true, isRouteLi: true, getAttribute: () => '12' },
      // Modal rows share data-route-id but must not be bulk-toggled.
      { inPlanning: false, isRouteLi: false, getAttribute: () => '99' },
      { inPlanning: false, isRouteLi: false, getAttribute: () => '11' }
    ]

    assert.deepEqual(planningBulkActionRouteIds(makeDoc(nodes)), ['11', '12'])
  })

  it('skips the API call when the sidebar has no route rows', () => {
    assert.equal(shouldSkipBulkAction([]), true)
    assert.equal(shouldSkipBulkAction(planningBulkActionRouteIds(makeDoc([]))), true)
    assert.equal(shouldSkipBulkAction(['11']), false)
  })
})

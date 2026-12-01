// Copyright © Cartoway
// Keep in sync with planningRouteSortableShouldEnable in app/assets/javascripts/plannings.js
import assert from 'node:assert/strict'
import { describe, it } from 'node:test'

function planningRouteSortableShouldEnable(isVisible, moveStopsUsable) {
  return !!(isVisible && moveStopsUsable)
}

describe('planning route sortable after hide/show', () => {
  it('re-enables drag when a route is shown again and moves are usable', () => {
    assert.equal(planningRouteSortableShouldEnable(false, true), false)
    assert.equal(planningRouteSortableShouldEnable(true, true), true)
  })

  it('stays disabled when moves are not usable even if the route is visible', () => {
    assert.equal(planningRouteSortableShouldEnable(true, false), false)
  })
})

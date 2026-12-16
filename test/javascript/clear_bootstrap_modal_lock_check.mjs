// Runnable check: node test/javascript/clear_bootstrap_modal_lock_check.mjs
import assert from 'node:assert/strict'
import { clearBootstrapModalLock } from '../../app/javascript/utils/clear_bootstrap_modal_lock.js'

function fakeDoc ({ hasShow = false } = {}) {
  const removed = []
  const body = {
    classList: { remove (...args) { removed.push(['class', ...args]) } },
    style: { removeProperty (name) { removed.push(['style', name]) } }
  }
  const backdrops = [{ remove () { removed.push(['backdrop']) } }]
  return {
    body,
    querySelector (sel) {
      if (sel === '.modal.show') return hasShow ? {} : null
      return null
    },
    querySelectorAll (sel) {
      return sel === '.modal-backdrop' ? backdrops : []
    },
    removed
  }
}

const locked = fakeDoc({ hasShow: false })
clearBootstrapModalLock(locked)
assert.deepEqual(locked.removed, [
  ['class', 'modal-open'],
  ['style', 'overflow'],
  ['style', 'padding-right'],
  ['backdrop']
])

const open = fakeDoc({ hasShow: true })
clearBootstrapModalLock(open)
assert.deepEqual(open.removed, [])

console.log('clear_bootstrap_modal_lock_check: ok')

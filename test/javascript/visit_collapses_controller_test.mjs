// Copyright © Cartoway
import assert from 'node:assert/strict'
import fs from 'node:fs'
import { describe, it } from 'node:test'

const src = fs.readFileSync(
  new URL('../../app/javascript/controllers/v2/visit_collapses_controller.js', import.meta.url),
  'utf8'
)

const lookbook = fs.readFileSync(
  new URL('../../test/components/previews/design_system/layout_chrome_preview/form_sidebar_chrome.html.haml', import.meta.url),
  'utf8'
)

describe('visit collapses controller', () => {
  it('targets only direct visit body collapses, not nested related-list ones', () => {
    assert.match(src, /\.visit-fieldset\s*>\s*\.collapse/)
    assert.doesNotMatch(src, /querySelectorAll\(\s*["']\.visit-fieldset \.collapse["']\s*\)/)
  })

  it('lookbook form sidebar nests related lists inside the visit collapse', () => {
    assert.match(lookbook, /legend\.scheduler-border[\s\S]*accordion-toggle[\s\S]*\.collapse\.show#lookbook-collapse-visit/)
    assert.match(lookbook, /\.collapse\.show#lookbook-collapse-visit[\s\S]*\.related-list[\s\S]*lookbook-related-plannings/)
    assert.match(lookbook, /#lookbook-related-operations[\s\S]*\.related-list-past[\s\S]*lookbook-related-operations-past/)
  })
})

const lookbookCss = fs.readFileSync(
  new URL('../../app/assets/stylesheets/lookbook_preview.scss', import.meta.url),
  'utf8'
)

describe('lookbook form sidebar chrome styles', () => {
  it('loads collapse_toggle so related-list accordions match destinations sidebar', () => {
    assert.match(lookbookCss, /@import\s+"v2\/collapse_toggle"/)
    assert.match(lookbookCss, /@import\s+"v2\/related_list"/)
  })
})

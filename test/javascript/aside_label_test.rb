# frozen_string_literal: true

require 'test_helper'
require 'shellwords'
require 'fileutils'
require 'json'

class AsideLabelTest < ActiveSupport::TestCase
  # Real Ruby live bag → JS asideLabel (parity with SSR I18n for template kinds).
  test 'asideLabel matches Asides.live_i18n templates for every I18N_KEYS kind' do
    Dir.mktmpdir do |dir|
      FileUtils.cp(Rails.root.join('app/javascript/lib/aside_label.js'), File.join(dir, 'aside_label.mjs'))
      bag_path = File.join(dir, 'live_i18n.json')
      check = File.join(dir, 'check.mjs')

      I18n.with_locale(:fr) do
        File.write(bag_path, OperationStops::Asides.live_i18n.merge(
          'stop_status' => I18n.t('plannings.edit.stop_status'),
          'stop_store_status' => I18n.t('plannings.edit.stop_store_status'),
          'stop_rest_status' => I18n.t('plannings.edit.stop_rest_status')
        ).to_json)

        expectations = {
          'en_route' => { item: { kind: 'en_route' }, payload: {}, want: I18n.t('operations.show.en_route') },
          'exception' => { item: { kind: 'exception' }, payload: {}, want: I18n.t('plannings.edit.stop_status.exception') },
          'late_risk' => { item: { kind: 'late_risk' }, payload: {}, want: I18n.t('operations.show.late_risk') },
          'plan_gap' => { item: { kind: 'plan_gap', count: 12 }, payload: {}, want: I18n.t('operations.show.plan_gap', count: 12) },
          'window_late' => { item: { kind: 'window_late', count: 5 }, payload: {}, want: I18n.t('operations.show.window_late', count: 5) }
        }

        File.write(check, <<~JS)
          import { readFileSync } from 'fs'
          import { asideLabel } from './aside_label.mjs'

          const assert = (cond, msg) => { if (!cond) { console.error(msg); process.exit(1) } }
          const i18n = JSON.parse(readFileSync(#{bag_path.to_json}, 'utf8'))
          const cases = #{expectations.to_json}

          for (const [name, spec] of Object.entries(cases)) {
            const got = asideLabel(spec.item, spec.payload, i18n)
            assert(got === spec.want, name + ': expected ' + JSON.stringify(spec.want) + ' got ' + JSON.stringify(got))
          }

          assert(asideLabel({ kind: 'delay', count: -3 }, {}, i18n) === '-3 min', 'delay early')
          assert(asideLabel({ kind: 'delay', count: 4 }, {}, i18n) === '+4 min', 'delay late')
          assert(
            asideLabel({ kind: 'status' }, { status: 'delivered', kind: 'visit' }, i18n) === i18n.stop_status.delivered,
            'visit status'
          )
          assert(
            asideLabel({ kind: 'status' }, { status: 'rejected', kind: 'store' }, i18n) === i18n.stop_status.rejected,
            'store falls back to stop_status'
          )
          assert(
            asideLabel({ kind: 'status' }, { status: 'weird', kind: 'visit' }, i18n) === 'weird',
            'unknown status keeps code'
          )
          assert(asideLabel({ kind: 'unknown' }, {}, i18n) === null, 'unknown kind')

          console.log('ok')
        JS
      end

      out = `node #{Shellwords.escape(check)} 2>&1`
      assert_equal "ok\n", out
    end
  end
end

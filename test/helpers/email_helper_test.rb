# frozen_string_literal: true

require 'test_helper'

# CID embed integration coverage lives in UserMailerTest.
# helper(EmailHelper) is for views — test it as a view helper, not on the mailer instance.
class EmailHelperTest < ActionView::TestCase
  include EmailHelper

  test 'email_image_tag skips svg' do
    path = Rails.root.join('app/assets/images/logo.svg')
    assert path.file?, 'fixture svg must exist'

    assert_nil email_image_tag(path, alt: 'Logo')
  end

  test 'email_primary_button_tag uses v2 primary fill' do
    html = email_primary_button_tag('https://example.com', 'Go')

    assert_includes html, "background-color: #{EmailHelper::V2[:primary]}"
    assert_includes html, 'border-radius: 3px'
    assert_includes html, 'Montserrat'
    refute_includes html, '#13b0ca'
  end
end

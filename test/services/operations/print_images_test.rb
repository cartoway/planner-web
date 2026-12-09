# frozen_string_literal: true

require 'test_helper'
require 'vips'

class Operations::PrintImagesTest < ActiveSupport::TestCase
  test 'trim_image crops near-white margins from a tall canvas' do
    skip 'libvips required' unless vips_available?

    # White 200x400 canvas with a small black mark near the top (uchar PNG).
    canvas = (Vips::Image.black(200, 400) + 255).cast(:uchar)
    mark = Vips::Image.black(40, 20).cast(:uchar)
    source = canvas.insert(mark, 80, 20)
    assert_equal 400, source.height

    bytes, content_type = Operations::PrintImages.send(:trim_image, source.write_to_buffer('.png'), resize: false)
    assert bytes.present?
    assert_match(%r{\Aimage/}, content_type)

    trimmed = Vips::Image.new_from_buffer(bytes, '')
    assert_operator trimmed.height, :<, 80
    assert_operator trimmed.width, :<=, 200
  end

  def vips_available?
    Vips::Image.black(1, 1)
    true
  rescue LoadError, Vips::Error
    false
  end
end

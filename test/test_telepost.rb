# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright (c) 2018-2026 Yegor Bugayenko
# SPDX-License-Identifier: MIT

require 'stringio'
require 'tmpdir'
require 'yaml'
require_relative '../lib/telepost'
require_relative 'test__helper'

# Telepost test.
# Author:: Yegor Bugayenko (yegor256@gmail.com)
# Copyright:: Copyright (c) 2018-2026 Yegor Bugayenko
# License:: MIT
class TelepostTest < Minitest::Test
  MESSAGE = { message_id: 1, date: 0, chat: { id: 42, type: 'private' } }.freeze
  RESPONSE = { ok: true, result: MESSAGE }.to_json
  MEDIA_RESPONSE = { ok: true, result: [MESSAGE] }.to_json

  def test_fake_posting
    tp = Telepost::Fake.new
    tp.run
    tp.post(123, 'This is', 'a simple', 'message')
    assert_equal(1, tp.sent.count)
  end

  def test_fake_spam
    Telepost::Fake.new.spam('how are you all?')
  end

  def test_fake_attaches
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'dump.txt')
      File.write(file, 'payload')
      tp = Telepost::Fake.new
      tp.attach(77, file, caption: 'logs')
      assert_equal(1, tp.sent.count, 'attachment was not recorded by Fake')
    end
  end

  def test_fake_attach_format_is_recognizable
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'snapshot.sql')
      File.write(file, 'select 1')
      tp = Telepost::Fake.new
      tp.attach(99, file)
      refute_nil(tp.sent.first[/snapshot\.sql/], 'basename is missing from Fake record')
    end
  end

  def test_sends_attachment
    WebMock.disable_net_connect!
    stub_request(:post, 'https://api.telegram.org/botfoo/sendDocument')
      .with { |req| req.body.include?('name="document"; filename="note.txt"') && req.body.include?('hi there') }
      .to_return(body: RESPONSE)
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'note.txt')
      File.write(file, 'hi there')
      Telepost.new('foo').attach(42, file, caption: 'see attached')
    end
    assert_requested(:post, 'https://api.telegram.org/botfoo/sendDocument')
  end

  def test_sends_attachment_with_io
    WebMock.disable_net_connect!
    stub_request(:post, 'https://api.telegram.org/botbar/sendDocument').to_return(body: RESPONSE)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'data.bin')
      File.write(path, 'x')
      File.open(path, 'rb') do |io|
        Telepost.new('bar').attach(7, io)
      end
    end
  end

  def test_sends_pipe_as_document
    WebMock.disable_net_connect!
    stub_request(:post, 'https://api.telegram.org/botfoo/sendDocument')
      .with { |req| req.body.include?('name="document"; filename="attachment"') && req.body.include?("pipe\x00bytes") }
      .to_return(body: RESPONSE)
    IO.pipe do |reader, writer|
      writer.write("pipe\x00bytes")
      writer.close
      Telepost.new('foo').attach(42, reader)
      refute_predicate(reader, :closed?, 'caller owns the pipe')
    end
    assert_requested(:post, 'https://api.telegram.org/botfoo/sendDocument')
  end

  def test_sends_string_io_as_document
    WebMock.disable_net_connect!
    stub_request(:post, 'https://api.telegram.org/botfoo/sendDocument')
      .with { |req| req.body.include?('name="document"; filename="attachment"') && req.body.include?('stream bytes') }
      .to_return(body: RESPONSE)
    stream = StringIO.new('stream bytes')
    Telepost.new('foo').attach(42, stream)
    refute_predicate(stream, :closed?, 'caller owns the stream')
    assert_requested(:post, 'https://api.telegram.org/botfoo/sendDocument')
  end

  def test_sends_pathless_album_as_documents
    WebMock.disable_net_connect!
    stub_request(:post, 'https://api.telegram.org/botfoo/sendMediaGroup')
      .with { |req| req.body.scan('"type":"document"').size == 2 && req.body.include?('first bytes') && req.body.include?('second bytes') }
      .to_return(body: MEDIA_RESPONSE)
    streams = [StringIO.new('first bytes'), StringIO.new('second bytes')]
    Telepost.new('foo').attach(42, streams)
    assert(streams.none?(&:closed?), 'caller owns both streams')
    assert_requested(:post, 'https://api.telegram.org/botfoo/sendMediaGroup')
  end

  def test_cleans_up_chunked_upload
    stream = StringIO.new('x' * 131_072)
    stream.define_singleton_method(:read) { |length, *args| super(length, *args) }
    api = Object.new
    api.define_singleton_method(:send_document) { |document:, **| [document.io, document.local_path, document.io.size] }
    tp = Telepost.new('foo')
    tp.instance_variable_set(:@bot, Struct.new(:api).new(api))
    staged, path, length = tp.attach(42, stream)
    assert_equal(131_072, length)
    assert_predicate(staged, :closed?)
    refute_path_exists(path)
  end

  def test_removes_staged_album_after_upload_failure
    streams = [StringIO.new('one'), StringIO.new('two')]
    staged = []
    api = Object.new
    api.define_singleton_method(:send_media_group) do |file0:, file1:, **|
      staged.push(file0, file1)
      raise(IOError, 'failed upload')
    end
    tp = Telepost.new('foo')
    tp.instance_variable_set(:@bot, Struct.new(:api).new(api))
    assert_raises(IOError) { tp.attach(42, streams) }
    assert_equal([true, true], staged.map { |upload| upload.io.closed? })
    refute(staged.any? { |upload| File.exist?(upload.local_path) })
  end

  def test_sends_lone_image_as_photo
    WebMock.disable_net_connect!
    stub_request(:post, 'https://api.telegram.org/botfoo/sendPhoto').to_return(body: RESPONSE)
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'chart.png')
      File.write(file, 'png')
      Telepost.new('foo').attach(42, file, caption: 'look')
    end
    assert_requested(:post, 'https://api.telegram.org/botfoo/sendPhoto')
  end

  def test_sends_lone_image_io_as_photo
    WebMock.disable_net_connect!
    stub_request(:post, 'https://api.telegram.org/botbar/sendPhoto').to_return(body: RESPONSE)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'shot.JPEG')
      File.write(path, 'x')
      File.open(path, 'rb') do |io|
        Telepost.new('bar').attach(7, io)
      end
    end
    assert_requested(:post, 'https://api.telegram.org/botbar/sendPhoto')
  end

  def test_fake_attaches_a_group
    Dir.mktmpdir do |dir|
      one = File.join(dir, 'a.png')
      two = File.join(dir, 'b.png')
      File.write(one, 'x')
      File.write(two, 'y')
      tp = Telepost::Fake.new
      tp.attach(77, [one, two], caption: 'shots')
      assert_equal(1, tp.sent.count, 'media group must be recorded as a single call')
      assert_match(/attach-group:a\.png,b\.png/, tp.sent.first)
      assert_match(/caption=shots/, tp.sent.first)
    end
  end

  def test_sends_gif_as_animation
    WebMock.disable_net_connect!
    stub_request(:post, 'https://api.telegram.org/botfoo/sendAnimation')
      .with { |req| req.body.include?('name="animation"') && req.body.include?('look') }
      .to_return(body: RESPONSE)
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'clip.gif')
      File.write(file, 'GIF89a')
      Telepost.new('foo').attach(42, file, caption: 'look')
    end
    assert_requested(:post, 'https://api.telegram.org/botfoo/sendAnimation')
  end

  def test_sends_gif_io_as_animation
    WebMock.disable_net_connect!
    stub_request(:post, 'https://api.telegram.org/botbar/sendAnimation').to_return(body: RESPONSE)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'clip.GIF')
      File.write(path, 'GIF89a')
      File.open(path, 'rb') do |io|
        Telepost.new('bar').attach(7, io)
        refute_predicate(io, :closed?, 'caller-owned GIF must remain open')
      end
    end
    assert_requested(:post, 'https://api.telegram.org/botbar/sendAnimation')
  end

  def test_sends_album_gifs_as_documents
    WebMock.disable_net_connect!
    stub_request(:post, 'https://api.telegram.org/botfoo/sendMediaGroup')
      .with { |req| req.body.scan('"type":"document"').size == 2 }
      .to_return(body: MEDIA_RESPONSE)
    Dir.mktmpdir do |dir|
      one = File.join(dir, 'a.gif')
      two = File.join(dir, 'b.GIF')
      File.write(one, 'GIF89a')
      File.write(two, 'GIF89a')
      File.open(two, 'rb') do |io|
        Telepost.new('foo').attach(42, [one, io], caption: 'clips')
      end
    end
    assert_requested(:post, 'https://api.telegram.org/botfoo/sendMediaGroup')
  end

  def test_sends_media_group
    WebMock.disable_net_connect!
    stub_request(:post, 'https://api.telegram.org/botfoo/sendMediaGroup').to_return(body: MEDIA_RESPONSE)
    Dir.mktmpdir do |dir|
      one = File.join(dir, 'a.png')
      two = File.join(dir, 'b.jpg')
      File.write(one, 'x')
      File.write(two, 'y')
      assert_instance_of(Telegram::Bot::Types::Message, Telepost.new('foo').attach(42, [one, two], caption: 'see album').first)
    end
  end

  def test_sends_single_message
    WebMock.disable_net_connect!
    stub_request(:post, 'https://api.telegram.org/botfoo/sendMessage').to_return(body: RESPONSE)
    message = Telepost.new('foo').post(42, 'hello!')
    assert_instance_of(Telegram::Bot::Types::Message, message)
    assert_equal(42, message.chat.id)
  end

  def test_sends_simple_spam
    WebMock.disable_net_connect!
    stub_request(:post, 'https://api.telegram.org/bottoken/sendMessage').to_return(body: RESPONSE)
    Telepost.new('token', chats: [42]).spam('hey!')
  end

  def test_listens
    WebMock.disable_net_connect!
    stub_request(
      :post,
      'https://api.telegram.org/botxx/getUpdates'
    ).to_return(
      body: { ok: true, result: [{ update_id: 1, message: MESSAGE.merge(text: 'hello!') }] }.to_json
    )
    received = nil
    Telepost.new('xx').run do |chat, text|
      received = [chat, text]
      break
    end
    assert_equal([42, 'hello!'], received)
  end

  def test_skips_nil_message_when_listening
    tp = Telepost.new('xx')
    bot = Object.new
    bot.define_singleton_method(:listen) { |&blk| blk.call(nil) }
    tp.instance_variable_set(:@bot, bot)
    invoked = false
    tp.run { |_chat, _msg| invoked = true }
    refute(invoked, 'block must not be invoked when telegram delivers a nil update payload')
  end

  def test_skips_message_without_chat_when_listening
    tp = Telepost.new('xx')
    bot = Object.new
    bot.define_singleton_method(:listen) { |&blk| blk.call(Object.new) }
    tp.instance_variable_set(:@bot, bot)
    invoked = false
    tp.run { |_chat, _msg| invoked = true }
    refute(invoked, 'block must not be invoked when the update carries no chat')
  end

  def test_yields_chat_id_and_text_when_listening
    tp = Telepost.new('xx')
    msg = Struct.new(:chat, :text).new(Struct.new(:id).new(7), 'hello')
    bot = Object.new
    bot.define_singleton_method(:listen) { |&blk| blk.call(msg) }
    tp.instance_variable_set(:@bot, bot)
    seen = nil
    tp.run { |chat, text| seen = [chat, text] }
    assert_equal([7, 'hello'], seen, 'chat id and text were not delivered to the block')
  end

  def test_yields_sender_username_when_listening
    tp = Telepost.new('xx')
    msg = Struct.new(:chat, :text, :from).new(Struct.new(:id).new(7), 'hello', Struct.new(:username).new('jeff'))
    bot = Object.new
    bot.define_singleton_method(:listen) { |&blk| blk.call(msg) }
    tp.instance_variable_set(:@bot, bot)
    seen = nil
    tp.run { |_chat, _text, user| seen = user }
    assert_equal('jeff', seen, 'sender username was not delivered to the block')
  end

  def test_yields_nil_sender_when_update_has_no_from
    tp = Telepost.new('xx')
    msg = Struct.new(:chat, :text, :from).new(Struct.new(:id).new(7), 'hello', nil)
    bot = Object.new
    bot.define_singleton_method(:listen) { |&blk| blk.call(msg) }
    tp.instance_variable_set(:@bot, bot)
    seen = 'unset'
    tp.run { |_chat, _text, user| seen = user }
    assert_nil(seen, 'sender must be nil when the update has no from')
  end

  def test_real_posting
    WebMock.enable_net_connect!
    cfg = '/code/home/assets/zerocracy/baza.yml'
    skip unless File.exist?(cfg)
    yaml = YAML.safe_load_file(cfg)
    Telepost.new(
      yaml['tg']['token'],
      chats: [Integer(yaml['tg']['admin_chat'].to_s, 10)]
    ).spam('This is just a test message from telepost test')
  end
end

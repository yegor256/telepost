# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright (c) 2018-2026 Yegor Bugayenko
# SPDX-License-Identifier: MIT

require 'telegram/bot'
require 'tempfile'

# Telepost is a simple gateway to Telegram, which can post messages and
# respond to primitive requests:
#
#  require 'telepost'
#  tp = Telepost.new('... secret token ...')
#  tp.run do |chat, msg, user|
#    # Reply to the message via tp.post(chat, msg), user is the sender
#  end
#
# For more information read
# {README}[https://github.com/yegor256/telepost/blob/master/README.md] file.
#
# Author:: Yegor Bugayenko (yegor256@gmail.com)
# Copyright:: Copyright (c) 2018-2026 Yegor Bugayenko
# License:: MIT
class Telepost
  # Fake implementation for testing
  #
  # @note Use this class for testing purposes
  class Fake
    attr_reader :sent

    def initialize
      @sent = []
    end

    def run; end

    def spam(*lines)
      post(0, lines)
    end

    def post(chat, *lines)
      @sent << "#{chat}: #{lines.join(' ')}"
    end

    def attach(chat, file, caption: nil)
      @sent <<
        if file.is_a?(Array)
          "#{chat}: [attach-group:#{names(file)}#{cap(caption)}]"
        else
          "#{chat}: [attach:#{names([file])}#{cap(caption)}]"
        end
    end

    private

    def names(files)
      files.map { |f| File.basename(f.is_a?(String) ? f : f.path) }.join(',')
    end

    def cap(caption)
      caption.nil? ? '' : " caption=#{caption}"
    end
  end

  # When can't post a message
  #
  # @note Raised when message posting fails
  class CantPost < StandardError; end

  attr_reader :client

  # Makes a new object. To obtain a token you should talk
  # to the @BotFather in Telegram.
  #
  # @param token [String] Telegram bot token
  # @param chats [Array<Integer>] Optional list of chat IDs
  def initialize(token, chats: [])
    @token = token
    @chats = chats
    @bot = Telegram::Bot::Client.new(@token)
  end

  # You can run a chat bot to listen to the messages coming to it, in
  # a separate thread.
  #
  # @yield [Integer, String, String, nil] Yields chat ID, message text, and
  #   sender username, which is +nil+ when the sender has no username or the
  #   update has no sender
  # @return [void]
  # @raise [RuntimeError] If no block is given
  def run
    raise(RuntimeError, 'Block must be given') unless block_given?
    @bot.listen do |message|
      next unless message.respond_to?(:chat)
      next if message.chat.nil?
      yield(
        message.chat.id,
        message.respond_to?(:text) ? message.text : '',
        message.respond_to?(:from) ? message.from&.username : nil
      )
    end
  rescue Net::OpenTimeout
    retry
  end

  # Send the message (lines will be concatenated with a space
  # between them) to the chats provided in the constructor
  # and encapsulated.
  #
  # @param lines [Array<String>] Message lines to send
  # @return [void]
  def spam(*lines)
    @chats.each do |chat|
      post(chat, *lines)
    end
  end

  # Post a single message to the designated chat room. The
  # chat argument can either be an integer, if you know the
  # chat ID, or the name of the channel (your bot has to
  # be the admin there). The lines provided will be
  # concatenated with a space between them.
  #
  # @param chat [Integer, String] Chat ID or channel name
  # @param lines [Array<String>] Message lines to send
  # @return [Telegram::Bot::Types::Message] The sent message object
  def post(chat, *lines, parse_mode: 'Markdown')
    @bot.api.send_message(chat_id: chat, parse_mode:, disable_web_page_preview: true, text: lines.join(' '))
  end

  # Attach a file to the chat. The file argument can either be a
  # path (String) or an open IO/File. The filename shown in Telegram
  # comes from the basename of the path. Pathless streams are copied
  # to a temporary file until EOF and sent as documents named
  # +attachment+. A file with an image extension goes out as a photo
  # via +sendPhoto+, so Telegram shows it inline. GIFs use +sendAnimation+,
  # and everything else goes out as a document via +sendDocument+.
  #
  # When +file+ is an +Array+, all of its items are posted as a single
  # grouped message (a Telegram "album") via +sendMediaGroup+. Items
  # with an image extension are wrapped in +InputMediaPhoto+, the rest
  # in +InputMediaDocument+, including GIFs because albums do not support
  # animations. The +caption+ is attached to the first
  # item only, so the album shows one caption.
  #
  # @param chat [Integer, String] Chat ID or channel name
  # @param file [String, File, IO, Array] File (or array of files) to attach
  # @param caption [String, nil] Optional caption for the attachment
  # @param parse_mode [String] Parse mode used for the caption
  # @return [Telegram::Bot::Types::Message] The sent message object
  def attach(chat, file, caption: nil, parse_mode: 'Markdown')
    staged = []
    return album(chat, file, staged, caption:, parse_mode:) if file.is_a?(Array)
    io = upload(file, staged)
    if extension(file) == '.gif'
      @bot.api.send_animation(chat_id: chat, animation: io, caption:, parse_mode:)
    elsif photo?(file)
      @bot.api.send_photo(chat_id: chat, photo: io, caption:, parse_mode:)
    else
      @bot.api.send_document(chat_id: chat, document: io, caption:, parse_mode:)
    end
  ensure
    staged.each(&:close!)
    io.close if file.is_a?(String) && io.respond_to?(:close)
  end

  PHOTO_EXTENSIONS = %w[.jpg .jpeg .png .webp].freeze

  private

  def album(chat, files, staged, caption: nil, parse_mode: 'Markdown')
    opened = []
    params = { chat_id: chat }
    params[:media] =
      files.each_with_index.map do |file, idx|
        io = upload(file, staged)
        opened << io if file.is_a?(String)
        params[:"file#{idx}"] = io
        attrs = { media: "attach://file#{idx}" }
        if idx.zero? && !caption.nil?
          attrs[:caption] = caption
          attrs[:parse_mode] = parse_mode
        end
        klass(file).new(**attrs)
      end
    @bot.api.send_media_group(**params)
  ensure
    opened.each(&:close)
  end

  def upload(file, staged)
    return Faraday::UploadIO.new(file, 'application/octet-stream', File.basename(file)) if file.is_a?(String)
    return file if path(file)
    temp = Tempfile.new('telepost', binmode: true)
    staged << temp
    IO.copy_stream(file, temp)
    temp.rewind
    Faraday::UploadIO.new(temp, 'application/octet-stream', 'attachment')
  end

  def klass(file)
    photo?(file) ? Telegram::Bot::Types::InputMediaPhoto : Telegram::Bot::Types::InputMediaDocument
  end

  def photo?(file)
    PHOTO_EXTENSIONS.include?(extension(file))
  end

  def extension(file)
    File.extname(path(file).to_s).downcase
  end

  def path(file)
    return file if file.is_a?(String)
    file.path if file.respond_to?(:path)
  end
end

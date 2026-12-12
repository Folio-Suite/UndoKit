# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'digest'

module ScaleSourceAssertions
  def assert_persistence_sources(sources)
    # Keep these expectations independent of the runners' file discovery.
    %w[UndoKitPersistence/HistoryDatabase.swift
       UndoKitPersistence/Resources/History.xcdatamodeld/.xccurrentversion
       UndoKitPersistence/Resources/History.xcdatamodeld/HistoryV1.xcdatamodel/contents
       UndoKitPersistence/Resources/History.xcdatamodeld/HistoryV2.xcdatamodel/contents
       UndoKitPersistence/Resources/PrivacyInfo.xcprivacy].each do |path|
      assert_equal Digest::SHA256.file(File.expand_path("../#{path}", __dir__)).hexdigest, sources.fetch(path)
    end
  end
end

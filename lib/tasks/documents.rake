namespace :documents do
  desc 'Queue the analysis of spreadsheets that have never been read'
  task check_unread_spreadsheets: :environment do
    FoiAttachment::SpreadsheetHold.unread.find_each do |attachment|
      attachment.file_blob.analyze_later
    end
  end

  desc 'Remove expired attachment edits, previews, and regulator packs'
  task clean_up: :environment do
    AttachmentManagement::CleanupJob.perform_now
    RegulatorPack.purge_expired!
  end

  desc 'Match approved documents against the topics\' search words again; ' \
       'run after changing those words'
  task rebuild_topic_matches: :environment do
    Disclosures::TopicMatch.rebuild
  end

  desc 'Check the search entries against the listed documents and repair ' \
       'any out of step; prints only when something was repaired'
  task check_search_entries: :environment do
    repaired = Disclosures::SearchEntry.repair!
    next if repaired.empty?

    remaining = Disclosures::SearchEntry.drifted_ids
    puts "Repaired #{repaired.size} search entries out of step with the " \
         "listed documents: #{repaired.join(', ')}"
    if remaining.any?
      puts "Still out of step after repair: #{remaining.join(', ')}"
    end
  end
end

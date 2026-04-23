namespace :github do
  desc "Ingest GitHub public push events"
  task ingest: :environment do
    Ingest::PollPublicEvents.new.call
  end

  desc "Run the enrichment worker loop"
  task worker: :environment do
    Workers::Runner.new(raise_on_errors: false).call
  end

  desc "Delete unreferenced avatar blobs after the retention window"
  task cleanup_blobs: :environment do
    Cleanup::PruneObjectBlobs.new.call
  end
end

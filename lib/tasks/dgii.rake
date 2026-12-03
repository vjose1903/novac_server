namespace :dgii do
  desc 'Run the durable DGII outbox worker'
  task outbox_work: :environment do
    %w[INT TERM].each { |signal| Signal.trap(signal) { DgiiSendWorker.stop! } }
    DgiiSendWorker.run_forever
  end

  desc 'Process at most one ready DGII outbox item'
  task outbox_once: :environment do
    DgiiSendWorker.process_one
  end
end

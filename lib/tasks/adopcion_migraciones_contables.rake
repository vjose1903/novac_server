namespace :contabilidad do
  namespace :migraciones_historicas do
    desc 'Inspecciona el esquema y las versiones históricas sin escribir'
    task preflight: :environment do
      puts JSON.pretty_generate(Contabilidad::AdopcionMigracionesHistoricas.new.preflight)
    end

    desc 'Adopta versiones históricas verificadas con evidencia y confirmación explícitas'
    task adoptar: :environment do
      id = Contabilidad::AdopcionMigracionesHistoricas.new.adopt!(
        evidence_path: ENV['EVIDENCIA_ADOPCION'], confirmation: ENV['CONFIRMAR_ADOPCION']
      )
      puts "Adopción registrada: #{id}"
    end

    desc 'Revierte únicamente las marcas de una adopción sin migraciones posteriores'
    task revertir: :environment do
      Contabilidad::AdopcionMigracionesHistoricas.new.revert!(
        id: ENV.fetch('ID_ADOPCION'), confirmation: ENV['CONFIRMAR_ADOPCION']
      )
      puts 'Marcas de adopción revertidas; se conserva la evidencia de auditoría.'
    end
  end
end

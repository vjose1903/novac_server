module Contabilidad
  class ProteccionAperturaContable
    # Los escritores GL y la aprobación serializan por los períodos afectados.
    def self.bloqueado?(asientos)
      asientos = asientos.compact
      ids = asientos.map(&:periodo_fiscal_id).compact.uniq.sort
      PeriodoFiscal.where(id: ids).order(:id).lock.load if ids.any?
      fechas = asientos.filter_map { |asiento| asiento.fecha_equivalente&.to_date }
      return false if fechas.empty?

      ::AperturaContable.joins(:periodo_fiscal).where(estado: 'aprobada')
        .where('periodos_fiscales.fecha_inicio > ?', fechas.min).exists?
    end
  end
end

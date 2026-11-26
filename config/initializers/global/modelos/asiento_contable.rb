module AsientoContable
	AUTOMATICO = "automatico"
	MANUAL     = "manual"
  CIERRE_ANUAL = "cierre_anual"

  def self.automatico
    return AUTOMATICO
  end

  def self.manual
    return MANUAL
  end

  def self.cierre_anual
    return CIERRE_ANUAL
  end
end

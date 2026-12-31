import AsterKit

/// What a plan may be used for, from the vendor's terms. The router asks before every request.
enum PlanRules {
    /// Work nobody is watching needs the person's express permission on every plan.
    static func background(_ context: UsageContext, isAllowed: Bool, name: String) -> String? {
        guard context.feature == "lumi", !isAllowed else { return nil }
        return LF("Lumi no gasta tu plan de %@ sin permiso. Dáselo en Ajustes › Modelos y planes o elige para Lumi otro modelo.", name)
    }
    /// Plans whose terms only cover someone at the keyboard.
    static func interactive(_ context: UsageContext, name: String) -> String? {
        guard context.feature != "chat" else { return nil }
        return LF("Las condiciones de %@ solo permiten usar el plan conversando. Elige otro modelo para este trabajo.", name)
    }
}

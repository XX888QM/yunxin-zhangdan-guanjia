import Foundation

/// 各分类「参考信息」字段的纯逻辑：标题、校验、脱敏、VoiceOver。
/// 持久化仍用 `BillPlan.bankCardNumber`（历史字段名），本组件只负责展示与输入语义。
enum SensitiveReferenceFormatter {
    static let titleMaxLength = 40
    static let payeeMaxLength = 40
    static let referenceMaxLength = 40
    static let noteMaxLength = 20

    /// 仅 ASCII 数字 0～9（不含全角/上标等 Unicode 数字）。
    private static let asciiDigits = CharacterSet(charactersIn: "0123456789")

    // MARK: - 字段文案

    static func fieldLabel(for category: BillCategory) -> String {
        switch category {
        case .creditCard: "卡号后四位"
        case .phone: "手机号"
        case .broadband: "宽带账号"
        case .rent, .property: "收款账户后四位"
        case .insurance: "保单号"
        case .mortgage, .carLoan: "贷款合同号"
        case .utilities: "缴费户号"
        case .custom, .buyNowPayLater, .socialInsurance, .tuition, .reminder: "参考信息"
        }
    }

    static func fieldPlaceholder(for category: BillCategory) -> String {
        switch category {
        case .creditCard: "输入后四位"
        case .phone: "输入手机号"
        case .broadband: "输入宽带账号"
        case .rent, .property: "输入后四位"
        case .insurance: "输入保单号"
        case .mortgage, .carLoan: "输入贷款合同号"
        case .utilities: "输入缴费户号"
        case .custom, .buyNowPayLater, .socialInsurance, .tuition, .reminder: "输入参考信息"
        }
    }

    static func emptyHint(for category: BillCategory) -> String {
        "\(fieldLabel(for: category))（选填）"
    }

    static func payeeLabel(for category: BillCategory) -> String? {
        switch category {
        case .creditCard: "持卡人"
        case .rent: "收款人"
        case .custom: "备注姓名"
        default: nil
        }
    }

    static func payeePlaceholder(for category: BillCategory) -> String {
        switch category {
        case .creditCard: "请输入姓名"
        case .rent: "请输入姓名"
        default: "选填"
        }
    }

    static func isNumericInput(for category: BillCategory) -> Bool {
        switch category {
        case .creditCard, .phone, .rent, .property: true
        case .broadband, .insurance, .mortgage, .carLoan, .custom,
             .utilities, .buyNowPayLater, .socialInsurance, .tuition, .reminder: false
        }
    }

    static func maxInputLength(for category: BillCategory) -> Int {
        switch category {
        case .creditCard, .rent, .property: 4
        case .phone: 20
        case .broadband, .insurance, .mortgage, .carLoan, .custom,
             .utilities, .buyNowPayLater, .socialInsurance, .tuition, .reminder: referenceMaxLength
        }
    }

    // MARK: - 清理

    /// 实时输入清理：仅数字字段剥除非 ASCII 数字；宽带/保险/自定义原样保留（含中间空格）。
    static func sanitizeLiveInput(_ raw: String, category: BillCategory) -> String {
        guard isNumericInput(for: category) else { return raw }
        return asciiDigitsOnly(raw)
    }

    /// 保存前清理：数字字段只留 ASCII 数字；文本字段 trim 首尾空白。
    static func sanitizeInput(_ raw: String, category: BillCategory) -> String {
        if isNumericInput(for: category) {
            return asciiDigitsOnly(raw)
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func asciiDigitsOnly(_ raw: String) -> String {
        String(raw.unicodeScalars.filter { asciiDigits.contains($0) }.map(Character.init))
    }

    private static func isASCIIDigitString(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { asciiDigits.contains($0) }
    }

    // MARK: - 校验

    /// 空值表示选填未填；非空则按分类校验。失败抛出明确文案。
    static func validateReference(_ raw: String, category: BillCategory) throws -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = sanitizeInput(raw, category: category)
        // 用户填了内容但清理后为空（如全角数字）→ 明确报错，不静默当选填
        if cleaned.isEmpty {
            if trimmed.isEmpty { return nil }
            if isNumericInput(for: category) {
                throw SensitiveReferenceError.digitsOnly(fieldLabel(for: category))
            }
            return nil
        }

        switch category {
        case .creditCard, .rent, .property:
            guard cleaned.count == 4, isASCIIDigitString(cleaned) else {
                throw SensitiveReferenceError.fourDigitsRequired(fieldLabel(for: category))
            }
            return cleaned
        case .phone:
            guard isASCIIDigitString(cleaned) else {
                throw SensitiveReferenceError.digitsOnly(fieldLabel(for: category))
            }
            guard (7...20).contains(cleaned.count) else {
                throw SensitiveReferenceError.phoneLength
            }
            return cleaned
        case .broadband, .insurance, .mortgage, .carLoan, .custom,
             .utilities, .buyNowPayLater, .socialInsurance, .tuition, .reminder:
            guard cleaned.count <= referenceMaxLength else {
                throw SensitiveReferenceError.tooLong(
                    fieldLabel(for: category),
                    max: referenceMaxLength
                )
            }
            return cleaned
        }
    }

    static func validateTitle(_ raw: String) throws -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw ValidationError.emptyBillName }
        guard cleaned.count <= titleMaxLength else {
            throw SensitiveReferenceError.tooLong("账单名称", max: titleMaxLength)
        }
        return cleaned
    }

    static func validatePayee(_ raw: String, category: BillCategory) throws -> String? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        guard payeeLabel(for: category) != nil else {
            return nil
        }
        guard cleaned.count <= payeeMaxLength else {
            throw SensitiveReferenceError.tooLong(
                payeeLabel(for: category) ?? "姓名",
                max: payeeMaxLength
            )
        }
        return cleaned
    }

    static func validateNote(_ raw: String) throws -> String? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        guard cleaned.count <= noteMaxLength else {
            throw SensitiveReferenceError.tooLong("备注", max: noteMaxLength)
        }
        return cleaned
    }

    // MARK: - 脱敏显示

    /// 详情/列表展示用。任意异常/超长旧数据都只暴露末尾脱敏片段，永不原样输出。
    static func displayText(_ value: String?, category: BillCategory) -> String {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return emptyHint(for: category)
        }
        switch category {
        case .creditCard:
            return "卡号尾号 \(lastFourDigits(from: value))"
        case .rent, .property:
            return "收款账户尾号 \(lastFourDigits(from: value))"
        case .phone:
            return "手机号 \(maskPhoneDigits(value))"
        case .broadband:
            return "宽带账号 \(maskTrailing(value))"
        case .insurance:
            return "保单号 \(maskTrailing(value))"
        case .mortgage, .carLoan:
            return "贷款合同号 \(maskTrailing(value))"
        case .utilities:
            return "缴费户号 \(maskTrailing(value))"
        case .custom, .buyNowPayLater, .socialInsurance, .tuition, .reminder:
            return "参考信息 \(maskTrailing(value))"
        }
    }

    /// VoiceOver：不朗读完整敏感信息。
    static func accessibilityDescription(_ value: String?, category: BillCategory) -> String {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return emptyHint(for: category)
        }
        switch category {
        case .creditCard:
            return "卡号尾号 \(lastFourDigits(from: value))"
        case .rent, .property:
            return "收款账户尾号 \(lastFourDigits(from: value))"
        case .phone:
            let masked = maskPhoneDigits(value)
            return "手机号已隐藏中间位数，显示为 \(masked)"
        case .broadband:
            return "宽带账号已隐藏，显示为 \(maskTrailing(value))"
        case .insurance:
            return "保单号已隐藏，显示为 \(maskTrailing(value))"
        case .mortgage, .carLoan:
            return "贷款合同号已隐藏，显示为 \(maskTrailing(value))"
        case .utilities:
            return "缴费户号已隐藏，显示为 \(maskTrailing(value))"
        case .custom, .buyNowPayLater, .socialInsurance, .tuition, .reminder:
            return "参考信息已隐藏，显示为 \(maskTrailing(value))"
        }
    }

    /// 永远只取最后四位 ASCII 数字；不足四位用 * 补齐视觉（无数字则 ****）。
    static func lastFourDigits(from value: String) -> String {
        let digits = asciiDigitsOnly(value)
        if digits.isEmpty { return "****" }
        if digits.count >= 4 { return String(digits.suffix(4)) }
        return String(repeating: "*", count: 4 - digits.count) + digits
    }

    /// 11 位：138****8000；其他长度隐藏中间。仅 ASCII 数字。
    static func maskPhone(_ value: String) -> String {
        maskPhoneDigits(value)
    }

    private static func maskPhoneDigits(_ value: String) -> String {
        let digits = asciiDigitsOnly(value)
        guard !digits.isEmpty else { return "****" }
        if digits.count == 11 {
            let prefix = digits.prefix(3)
            let suffix = digits.suffix(4)
            return "\(prefix)****\(suffix)"
        }
        if digits.count <= 4 {
            return String(repeating: "*", count: digits.count)
        }
        let head = min(2, digits.count / 3)
        let tail = min(4, digits.count - head)
        let stars = String(repeating: "*", count: max(2, digits.count - head - tail))
        return "\(digits.prefix(head))\(stars)\(digits.suffix(tail))"
    }

    /// 只显示末尾，例如 ****1234。
    static func maskTrailing(_ value: String, visibleTail: Int = 4) -> String {
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "****" }
        if cleaned.count <= visibleTail {
            return String(repeating: "*", count: cleaned.count)
        }
        return "****\(cleaned.suffix(visibleTail))"
    }
}

enum SensitiveReferenceError: Error, Equatable, LocalizedError {
    case fourDigitsRequired(String)
    case digitsOnly(String)
    case phoneLength
    case tooLong(String, max: Int)

    var errorDescription: String? {
        switch self {
        case .fourDigitsRequired(let field):
            "\(field)须为 4 位数字"
        case .digitsOnly(let field):
            "\(field)只能填写数字"
        case .phoneLength:
            "手机号长度须为 7～20 位数字"
        case .tooLong(let field, let max):
            "\(field)不能超过 \(max) 个字"
        }
    }
}

enum AppIdentity {
    static let name = "Nibble"

    // Keep both paths stable so pre-rename jobs find their exact data on disk.
    static let supportDirectory = "Luodian"
    static let partialPrefix = ".luodian-"
}

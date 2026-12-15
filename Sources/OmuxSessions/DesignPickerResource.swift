import Foundation

public enum DesignPickerResource {
    public static func script() throws -> String {
        guard let url = Bundle.main.url(forResource: "DesignPicker", withExtension: "txt")
            ?? Bundle.module.url(forResource: "DesignPicker", withExtension: "txt") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }
}

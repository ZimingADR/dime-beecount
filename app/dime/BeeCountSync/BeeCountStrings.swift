//
//  BeeCountStrings.swift
//  dime
//
//  Dedicated localization lookup table so upstream Localizable.strings
//  (checked strictly across 30+ locales + Android JSON by CI) stays untouched.
//

import Foundation

func bcString(_ key: String) -> String {
    NSLocalizedString(key, tableName: "BeeCountSync", bundle: .main, value: key, comment: "")
}

func bcFormat(_ key: String, _ args: CVarArg...) -> String {
    String(format: bcString(key), arguments: args)
}

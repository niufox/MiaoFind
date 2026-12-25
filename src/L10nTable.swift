import Foundation

// 一条翻译：英文 / 俄文
struct Tr {
    let en: String
    let ru: String
}

// 中文原文即 key；查不到就回退中文
enum L10nTable {
    static let table: [String: Tr] = {
        var d = [String: Tr]()
        d.reserveCapacity(320)
        addA(&d)
        addB(&d)
        addC(&d)
        return d
    }()
}

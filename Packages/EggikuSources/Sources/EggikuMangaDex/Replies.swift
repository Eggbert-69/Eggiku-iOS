import Foundation

struct ListReply<Item: Decodable>: Decodable {
    var data: [Item]
    var limit: Int
    var offset: Int
    var total: Int
}

struct OneReply<Item: Decodable>: Decodable { var data: Item }

/// Text by language. MangaDex sends an empty list instead of an empty object when there is none.
struct LocalText: Decodable {
    var values: [String: String] = [:]
    init(from decoder: any Decoder) throws {
        values = (try? decoder.singleValueContainer().decode([String: String].self)) ?? [:]
    }
    var english: String? { values["en"] }
    var any: String? { english ?? values.sorted { $0.key < $1.key }.first?.value }
}

struct MangaData: Decodable {
    struct Attributes: Decodable {
        var title: LocalText
        var altTitles: [LocalText]?
        var description: LocalText?
        var originalLanguage: String?
        var status: String?
        var contentRating: String?
        var tags: [Tag]?
    }
    struct Tag: Decodable {
        struct Attributes: Decodable { var name: LocalText }
        var attributes: Attributes
    }
    var id: String
    var attributes: Attributes
    var relationships: [Relationship]?
}

struct Relationship: Decodable {
    struct Attributes: Decodable {
        var name: String?
        var fileName: String?
        private enum Keys: String, CodingKey { case name, fileName }
        init(from decoder: any Decoder) throws {
            let box = try decoder.container(keyedBy: Keys.self)
            name = try? box.decode(String.self, forKey: .name)
            fileName = try? box.decode(String.self, forKey: .fileName)
        }
    }
    var id: String
    var type: String
    var attributes: Attributes?
}

struct ChapterData: Decodable {
    struct Attributes: Decodable {
        var volume: String?
        var chapter: String?
        var title: String?
        var translatedLanguage: String?
        var externalUrl: String?
        var isUnavailable: Bool?
        var readableAt: Date?
        var pages: Int?
    }
    var id: String
    var attributes: Attributes
    var relationships: [Relationship]?
}

struct AtHomeReply: Decodable {
    struct Files: Decodable {
        var hash: String
        var data: [String]
        var dataSaver: [String]?
    }
    var baseUrl: String
    var chapter: Files
}

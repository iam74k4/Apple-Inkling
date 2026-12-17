import Foundation

/// 問い合わせ先（要件 F-9）。OpusHall のサイトの、このアプリのサポートのページ（ほかのアプリと同じ置き場所）。
/// アプリの名前を決めたら（要件 S-1）、サイトの管理画面でページを作り、ここの名前もそろえる。
enum SupportLinks {
    static let support = URL(string: "https://opushall.dev/apps/item/inkling/support")!
}

#if DEBUG
import Foundation
import UIKit

/** Made-up papers for simulator screenshots (`-demo`). Never used on a phone with a real library. */
enum DemoData {
    @MainActor
    static func load(into store: PaperStore) {
        guard store.all().isEmpty else { return }
        func paper(_ title: String, _ vendor: String, _ type: String, _ date: String, _ cents: Int64?, _ tags: [String], details: [(String, String)] = [], daysAgo: Int64) {
            let p = Paper(createdAt: Clock.nowMs - daysAgo * 86_400_000, updatedAt: Clock.nowMs)
            p.title = title; p.vendor = vendor; p.docType = type; p.date = date
            p.totalCents = cents; p.currency = cents == nil ? nil : "ILS"; p.tags = tags
            p.details = details.map { KeyDetail(label: $0.0, value: $0.1) }
            p.aiState = aiDone; p.dirty = false; p.fileUploaded = true
            // A real one-page PDF, so the page preview and the full-screen viewer can be checked.
            let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
                ctx.beginPage()
                ([title, vendor, date] + p.details.map { "\($0.label): \($0.value)" }).enumerated().forEach { i, line in
                    (line as NSString).draw(at: CGPoint(x: 48, y: 60 + i * 28), withAttributes: [.font: UIFont.systemFont(ofSize: i == 0 ? 22 : 15)])
                }
            }
            if (try? pdf.write(to: PaperFiles.url(p.id))) != nil {
                p.fileLocal = true; p.mimeType = "application/pdf"; p.fileName = "\(title).pdf"
            }
            store.insert(p)
        }
        paper("Shufersal groceries", "Shufersal", "Receipt", "2026-10-12", 31240, ["Groceries"], daysAgo: 1)
        paper("019 Mobile bill, September 2026", "019 Mobile", "Invoice", "2026-10-01", 4990, ["Bills"], details: [("Account", "55120"), ("Due date", "2026-11-05")], daysAgo: 3)
        paper("Washing machine warranty", "Machsanei Hashmal", "Warranty", "2026-09-28", 249900, ["Home"], details: [("Serial", "WX-55821"), ("Valid until", "2026-12-01")], daysAgo: 0)
        paper("Car insurance 2026", "Harel", "Contract", "2026-09-15", 241000, ["Car"], details: [("Policy", "HR-2210-77"), ("Renewal date", "2027-09-15")], daysAgo: 9)
        paper("עבודה זוגית – שלב א", "", "Other", "2026-10-01", nil, ["Education"], daysAgo: 2)
        paper("Super-Pharm", "Super-Pharm", "Receipt", "2026-09-27", 8600, ["Health"], daysAgo: 12)
        paper("IKEA", "IKEA", "Receipt", "2026-09-02", 112900, ["Home"], daysAgo: 30)
        paper("Electric bill, August", "Israel Electric", "Invoice", "2026-08-30", 38820, ["Bills"], daysAgo: 40)
    }

    /** A mixed Hebrew list, an English one, and one with the AI's questions. */
    @MainActor
    static func loadShopping(into store: ShoppingStore) {
        guard store.all().isEmpty else { return }
        func list(_ title: String, _ state: ShopState, _ items: [ShopItem]) {
            let l = ShoppingList()
            l.title = title; l.items = items; l.state = state; l.dirty = false
            store.context.insert(l)
            store.save()
        }
        list("", .ready, [ShopItem(name: "Milk", quantity: "2", area: .dairy), ShopItem(name: "Apples", area: .produce)])
        var unclear = ShopItem(name: "חלב", area: .dairy)
        unclear.question = "חלב או חלה?"
        unclear.spot = "p1 C5-D6"
        unclear.choices = [ShopChoice(name: "חלב", area: .dairy, sure: 60), ShopChoice(name: "חלה", area: .bakery, sure: 35)]
        var tomatoes = ShopItem(name: "עגבניות", quantity: "1 ק״ג", area: .produce)
        tomatoes.question = "1 או 7 ק״ג?"
        tomatoes.spot = "p1 C3-E4"
        tomatoes.choices = [ShopChoice(name: "עגבניות", area: .produce, quantity: "1 ק״ג", sure: 80), ShopChoice(name: "עגבניות", area: .produce, quantity: "7 ק״ג", sure: 15)]
        list("ליל שישי", .asking, [tomatoes, unclear])
        if let l = store.all().first(where: { $0.state == .asking }) {
            let photo = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400)).jpegData(withCompressionQuality: 0.8) { ctx in
                UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
                ("עגבניות 1 ק״ג\nחלב" as NSString).draw(at: CGPoint(x: 250, y: 80), withAttributes: [.font: UIFont.systemFont(ofSize: 44)])
            }
            try? photo.write(to: PaperFiles.url(l.id))
        }
        list("שבת", .ready, [
            ShopItem(name: "חלב", quantity: "2", area: .dairy), ShopItem(name: "ביצים", quantity: "תבנית", area: .dairy, sure: 72),
            ShopItem(name: "עגבניות", quantity: "1 ק״ג", area: .produce), ShopItem(name: "מלפפונים", area: .produce, sure: 97),
            ShopItem(name: "חלה", quantity: "2", area: .bakery), ShopItem(name: "Coca-Cola Zero", quantity: "6", area: .drinks),
            ShopItem(name: "נייר טואלט", area: .cleaning), ShopItem(name: "פיתות", area: .bakery, done: true),
        ])
    }
}
#endif

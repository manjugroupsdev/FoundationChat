import Foundation

@main
struct PermissionLimitMessageTests {
    static func main() {
        func rejection(_ used: String, _ limit: String = "4", announced: String? = nil) -> String {
            "Monthly permission limit (\(announced ?? limit) hours) exceeded. You have used \(used)h of \(limit)h. Please apply for leave instead."
        }
        var checks = 0
        func expect(_ condition: @autoclosure () -> Bool) {
            precondition(condition())
            checks += 1
        }
        let screenshot = PermissionLimitMessage.rewrite(rejection("3.0833333333333333"))
        expect(screenshot == "This request exceeds your monthly permission limit. Used: 3 hr 5 min of 4 hr. Remaining: 55 min. Choose a shorter duration or apply for leave.")
        expect(PermissionLimitMessage.rewrite(rejection("0.5", "1.5")) == "This request exceeds your monthly permission limit. Used: 30 min of 1 hr 30 min. Remaining: 1 hr. Choose a shorter duration or apply for leave.")
        expect(PermissionLimitMessage.rewrite(rejection("2"))!.contains("Used: 2 hr of 4 hr. Remaining: 2 hr."))
        expect(PermissionLimitMessage.rewrite(rejection("0"))!.contains("Used: 0 min of 4 hr."))
        expect(PermissionLimitMessage.rewrite(rejection("0.25", "1").replacingOccurrences(of: " hours)", with: " hour)"))!.contains("Used: 15 min of 1 hr. Remaining: 45 min."))
        expect(PermissionLimitMessage.rewrite(rejection("0.9999999999999999"))!.contains("Used: 1 hr of 4 hr. Remaining: 3 hr."))
        expect(PermissionLimitMessage.rewrite(rejection("3.075"))!.contains("Remaining: 55 min."))
        expect(PermissionLimitMessage.rewrite(rejection("3.999")) == "This request exceeds your monthly permission limit. Used: 4 hr of 4 hr. Remaining: less than 1 min. Please apply for leave instead.")
        for (used, limit, displayed) in [("0", "0", "0 min of 0 min"), ("4", "4", "4 hr of 4 hr"), ("4.5", "4", "4 hr 30 min of 4 hr")] {
            expect(PermissionLimitMessage.rewrite(rejection(used, limit)) == "Monthly permission limit reached. Used: \(displayed). Please apply for leave instead.")
        }
        for text in ["Weekly permission limit exceeded", "Insufficient leave balance", rejection("-1"), rejection("NaN"), rejection("Infinity"), rejection("1e2"), rejection("1", "4", announced: "5"), rejection("100000000000000000000000"), rejection("1") + " Extra instruction"] {
            expect(PermissionLimitMessage.rewrite(text) == nil)
        }
        expect(PermissionLimitMessage.rewrite(screenshot!) == nil)
        expect(!screenshot!.contains("3.083"))
        print("PermissionLimitMessage: \(checks) checks passed")
    }
}

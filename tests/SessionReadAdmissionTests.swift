import Foundation

@main
struct SessionReadAdmissionTests {
    static func main() {
        var owner = SessionReadAdmission()
        owner.observe(token: "synthetic-a", subject: "staff-a")
        let a = owner.capture()
        precondition(owner.isCurrent(a))
        var anotherStore = SessionReadAdmission()
        anotherStore.observe(token: "synthetic-a", subject: "staff-a")
        precondition(!anotherStore.isCurrent(a), "Tickets belong to their originating session store")
        owner.observe(token: "synthetic-a", subject: "staff-a")
        precondition(owner.isCurrent(a), "Same-owner IAM/profile updates must not invalidate each other")
        owner.observe(token: "synthetic-b", subject: "staff-b")
        precondition(!owner.isCurrent(a), "Old IAM response must not resurrect another session")
        owner.observe(token: "synthetic-a", subject: "staff-a")
        precondition(!owner.isCurrent(a), "A-B-A must not revive a suspended request")
        let returnedA = owner.capture()
        precondition(owner.isCurrent(returnedA))
        owner.observe(token: nil, subject: nil)
        precondition(!owner.isCurrent(returnedA))
        owner.observe(token: "synthetic-a", subject: "staff-a")
        precondition(!owner.isCurrent(returnedA), "Signout/signin with same token still retires old work")
        let beforeSwitch = owner.capture()
        owner.observe(token: "synthetic-a", subject: "switched-staff")
        precondition(!owner.isCurrent(beforeSwitch), "Effective subject matters even with same bearer")
        let sameSubject = owner.capture()
        owner.observe(token: "synthetic-a", subject: "switched-staff", principal: "different-actor")
        precondition(!owner.isCurrent(sameSubject), "Actual principal is part of read ownership")
        print("SessionReadAdmission: owner transitions and same-owner refresh cases passed")
    }
}

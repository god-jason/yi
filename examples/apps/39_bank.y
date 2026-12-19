// 39 银行账户：继承 + 接口 + switch 分派 + 错误对象
interface Transferable {
    function withdraw(amount: int): bool
    function deposit(amount: int): void
}

class Account {
    var id: int = 0
    var owner: string = ""
    var balance: int = 0

    init(id: int, owner: string, balance: int) {
        this.id = id
        this.owner = owner
        this.balance = balance
    }

    function deposit(amount: int): void {
        if amount <= 0 {
            print("  拒绝：金额必须为正")
            return
        }
        this.balance += amount
    }

    function withdraw(amount: int): bool {
        if amount <= 0 || amount > this.balance {
            print("  拒绝：余额不足")
            return false
        }
        this.balance -= amount
        return true
    }

    function describe(): string {
        return "#" + (string)this.id + " " + this.owner + " 余额 " + (string)this.balance
    }

    function kind(): string {
        return "账户"
    }
}

class Savings extends Account {
    var rate: int = 3

    init(id: int, owner: string, balance: int, rate: int) {
        super(id, owner, balance)
        this.rate = rate
    }

    function kind(): string {
        return "储蓄"
    }

    function addInterest(): void {
        this.balance += this.balance * this.rate / 100
    }
}

class Credit extends Account {
    var limit: int = 0

    init(id: int, owner: string, balance: int, limit: int) {
        super(id, owner, balance)
        this.limit = limit
    }

    function kind(): string {
        return "信用"
    }

    function withdraw(amount: int): bool {
        if amount <= 0 || amount > this.balance + this.limit {
            print("  拒绝：超出额度")
            return false
        }
        this.balance -= amount
        return true
    }
}

function operate(a: Account, op: string, amount: int): void {
    print(op + " " + (string)amount + " 于 " + a.owner + "（" + a.kind() + "）")
    switch op {
        case "deposit":
            a.deposit(amount)
        case "withdraw":
            a.withdraw(amount)
        default:
            print("  未知操作")
    }
    print("  -> " + a.describe())
}

function main(): void {
    var accounts: Vector<Account> = []
    accounts.add(new Account(1, "甲", 1000))
    accounts.add(new Savings(2, "乙", 5000, 4))
    accounts.add(new Credit(3, "丙", 200, 3000))

    operate(accounts[0], "deposit", 500)
    operate(accounts[0], "withdraw", 2000)
    operate(accounts[1], "withdraw", 1000)
    operate(accounts[2], "withdraw", 2500)
    operate(accounts[2], "withdraw", 5000)

    var sa = accounts[1] as Savings
    sa.addInterest()
    print("计息后 " + sa.describe())

    print("接口判定")
    for a in accounts {
        print("  " + a.owner + " 可转账 " + (string)(a is Transferable))
    }

    var total = 0
    for a in accounts {
        total += a.balance
    }
    print("全行余额 " + (string)total)
}

// 16 类型别名与类型判定：alias、is、as
alias UserId uint32
alias Scores Map<string, int>
alias IdList Vector<int>

class Account {
    var id: UserId = 0
    var owner: string = ""

    init(id: UserId, owner: string) {
        this.id = id
        this.owner = owner
    }

    describe(): string {
        return "#" + (string)this.id + " " + this.owner
    }
}

class SavingsAccount extends Account {
    var rate: int = 3

    init(id: UserId, owner: string, rate: int) {
        super(id, owner)
        this.rate = rate
    }

    describe(): string {
        return super.describe() + "（储蓄 " + (string)this.rate + "%）"
    }
}

class CreditAccount extends Account {
    var limit: int = 0

    init(id: UserId, owner: string, limit: int) {
        super(id, owner)
        this.limit = limit
    }

    describe(): string {
        return super.describe() + "（信用额度 " + (string)this.limit + "）"
    }
}

function main(): void {
    var uid: UserId = 1001
    var scores: Scores = new Map<string, int>()
    scores.set("数学", 90)
    scores.set("语文", 85)
    var ids: IdList = [1, 2, 3]
    print("uid=" + (string)uid + " 科目数=" + (string)scores.size() + " id 数=" + (string)ids.length)
    for k in scores.keys() {
        print("  " + k + " " + (string)scores[k])
    }

    var accounts: Vector<Account> = []
    accounts.add(new Account(1, "甲"))
    accounts.add(new SavingsAccount(2, "乙", 4))
    accounts.add(new CreditAccount(3, "丙", 50000))
    for a in accounts {
        print(a.describe())
    }

    // is：运行期类型判定（含继承链）
    for a in accounts {
        var kind = "普通账户"
        if a is CreditAccount {
            kind = "信用账户"
        } else if a is SavingsAccount {
            kind = "储蓄账户"
        }
        print("  判定 " + kind)
        print("  都是账户 " + (string)(a is Account))
    }

    // as：受检转换后访问子类字段
    var second = accounts[1]
    if second is SavingsAccount {
        var sa = second as SavingsAccount
        print("利率 " + (string)sa.rate)
    }
    var third = accounts[2] as CreditAccount
    print("额度 " + (string)third.limit)

    print("是 Account " + (string)(accounts[0] is Account))
}

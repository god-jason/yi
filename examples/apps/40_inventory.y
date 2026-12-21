// 40 库存管理：Map 索引 + 类 + 增删改查 + 低库存预警


import "core"

class Item {
    var sku: string = ""
    var name: string = ""
    var qty: int = 0
    var price: int = 0

    init(sku: string, name: string, qty: int, price: int) {
        this.sku = sku
        this.name = name
        this.qty = qty
        this.price = price
    }

    value(): int {
        return this.qty * this.price
    }

    text(): string {
        return core.str_pad_right(this.sku, 8, " ") + core.str_pad_right(this.name, 8, " ") +
               core.str_pad_left((string)this.qty, 5, " ") + core.str_pad_left((string)this.price, 6, " ")
    }
}

class Inventory {
    var items: Map<string, Item>

    init() {
        this.items = new Map<string, Item>()
    }

    add(it: Item): void {
        this.items.set(it.sku, it)
    }

    remove(sku: string): bool {
        if !this.items.has(sku) {
            return false
        }
        this.items.delete(sku)
        return true
    }

    take(sku: string, n: int): bool {
        if !this.items.has(sku) {
            return false
        }
        var it = this.items[sku]
        if it.qty < n {
            return false
        }
        it.qty -= n
        return true
    }

    restock(sku: string, n: int): void {
        if this.items.has(sku) {
            var it = this.items[sku]
            it.qty += n
        }
    }

    totalValue(): int {
        var sum = 0
        for k in this.items.keys() {
            sum += this.items[k].value()
        }
        return sum
    }

    lowStock(threshold: int): Vector<string> {
        var out: Vector<string> = []
        for k in this.items.keys() {
            if this.items[k].qty < threshold {
                out.add(k)
            }
        }
        return out
    }

    dump(): void {
        for k in this.items.keys() {
            print("  " + this.items[k].text())
        }
    }
}

function main(): void {
    var inv = new Inventory()
    inv.add(new Item("SKU-001", "螺丝", 300, 2))
    inv.add(new Item("SKU-002", "垫片", 40, 1))
    inv.add(new Item("SKU-003", "轴承", 12, 35))
    inv.add(new Item("SKU-004", "电机", 3, 480))

    print("库存明细")
    inv.dump()
    print("总价值 " + (string)inv.totalValue())

    print("取货 SKU-001 x100 " + (string)inv.take("SKU-001", 100))
    print("取货 SKU-002 x100 " + (string)inv.take("SKU-002", 100))
    inv.restock("SKU-002", 200)
    print("补货后 SKU-002 数量 " + (string)inv.items["SKU-002"].qty)

    var low = inv.lowStock(20)
    print("低库存 " + core.str_join(low, ","))
    print("移除 SKU-004 " + (string)inv.remove("SKU-004"))
    print("移除不存在 " + (string)inv.remove("SKU-999"))
    print("剩余条目 " + (string)inv.items.size())
    print("最终总价值 " + (string)inv.totalValue())
}

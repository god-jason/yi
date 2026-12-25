// ============================================================================
// compiler / semantic —— 布局规划
//
// 计算（且只计算一次）：
//   * 每个实例字段的字节偏移与类的对象总大小
//   * 每个虚方法的虚表槽位（override 复用父类槽位）
//   * 接口方法到实现方法的映射（itab 生成依据）
//   * 接口 id（按"包名.接口名"的稳定哈希）
//
// 语义检查与代码生成都读这份布局，不再各算一遍 —— 这是旧实现里缓存误命中、
// 字段偏移错乱的主要来源。
// ============================================================================

import "common" { fnv1a_text }

export class LayoutPlanner {
    var context: SemanticContext

    init(context: SemanticContext) {
        this.context = context
    }

    planAll() {
        for class_info in this.context.allClasses {
            if class_info.isInterface() {
                class_info.objectSize = 0
                class_info.interfaceId = fnv1a_text(class_info.qualifiedName)
                continue
            }
            if class_info.isEnum() {
                /* 枚举成员是编译期整数，不产生独立对象 */
                class_info.objectSize = 8
                class_info.isResolved = true
                continue
            }
            this.planClass(class_info)
        }
    }

    planClass(class_info: ClassInfo) {
        if class_info.isResolved {
            return
        }
        /* POD 结构体：C 布局（无对象头、字段按自然宽度占位、尾部补齐） */
        if class_info.isPodStruct() {
            this.planPodStruct(class_info)
            return
        }
        /* 父类必须先布局（字段偏移与虚表槽都从父类继续） */
        if class_info.baseClass != nil && !class_info.baseClass.isResolved {
            this.planClass(class_info.baseClass)
        }
        var offset = class_info.headerSize
        if class_info.baseClass != nil {
            offset = class_info.baseClass.objectSize
        }
        for field in class_info.fields {
            if field.isStatic {
                continue
            }
            if field.type == nil {
                field.type = this.context.types.anyType()
            }
            var alignment = field.type.width
            if alignment > 8 {
                alignment = 8
            }
            if alignment <= 0 {
                alignment = 1
            }
            offset = align_up(offset, alignment)
            field.offset = offset
            var field_width = field.type.width
            if field_width <= 0 {
                field_width = 8
            }
            /* 后端所有字段读写都是 8 字节（mov r64, [base+disp]），
             * 所以窄字段（bool / byte / int32…）也必须各占 8 字节槽位；
             * 否则相邻字段会互相覆盖，指针字段被写坏后就是野指针崩溃。 */
            if field_width < 8 {
                field_width = 8
            }
            offset += field_width
        }
        class_info.objectSize = align_up(offset, 8)
        class_info.isResolved = true
        this.assignVtableSlots(class_info)
        this.fillInterfaceMethods(class_info)
    }

    /* POD 结构体布局：与 C 一致 —— 无对象头，字段按声明顺序、各自自然对齐，
     * 总大小补齐到最大对齐值。定长数组字段占 N * sizeof(T) 字节。 */
    planPodStruct(class_info: ClassInfo) {
        var offset = 0
        var max_alignment = 1
        for field in class_info.fields {
            if field.isStatic {
                continue
            }
            var alignment = pod_field_alignment(field.type)
            var width = pod_field_width(field.type)
            offset = align_up(offset, alignment)
            field.offset = offset
            offset += width
            if alignment > max_alignment {
                max_alignment = alignment
            }
        }
        class_info.headerSize = 0
        class_info.objectSize = align_up(offset, max_alignment)
        class_info.isResolved = true
    }

    /* 虚表槽位：父类已有同名方法就复用槽位（override），否则追加新槽。 */
    assignVtableSlots(class_info: ClassInfo) {
        var inherited: Vector<MethodInfo> = []
        var next_slot = 0
        if class_info.baseClass != nil {
            inherited = class_info.baseClass.collectVirtualMethods()
            next_slot = class_info.baseClass.vtableSize
        }
        for method in class_info.methods {
            if !method.isVirtual() {
                continue
            }
            var existing_slot = -1
            var index = 0
            while index < inherited.length {
                if inherited[index].name == method.name {
                    existing_slot = inherited[index].vtableSlot
                    break
                }
                index += 1
            }
            if existing_slot >= 0 {
                method.vtableSlot = existing_slot
            } else {
                method.vtableSlot = next_slot
                next_slot += 1
            }
        }
        class_info.vtableSize = next_slot
        class_info.vtableReady = true
    }

    /* 接口方法 → 实现方法。父接口的方法也合并进来。 */
    fillInterfaceMethods(class_info: ClassInfo) {
        class_info.interfaceMethods = []
        for interface_info in class_info.interfaces {
            this.collectInterfaceMethods(class_info, interface_info)
        }
    }

    collectInterfaceMethods(class_info: ClassInfo, interface_info: ClassInfo) {
        if interface_info == nil {
            return
        }
        /* 先合并父接口 */
        for parent_interface in interface_info.interfaces {
            this.collectInterfaceMethods(class_info, parent_interface)
        }
        for signature in interface_info.interfaceMethods {
            var implementation = class_info.findMethod(signature.name)
            if implementation == nil {
                this.context.bag.error(class_info.sourcePath,
                                       class_declaration_line(class_info),
                                       class_declaration_column(class_info),
                                       "S0030",
                                       "类 '" + class_info.name + "' 没有实现接口 '" +
                                       interface_info.name + "' 的方法 '" + signature.name + "'")
                continue
            }
            class_info.interfaceMethods.push(implementation)
        }
    }
}

/* 向上对齐到 alignment 的整数倍。 */
export function align_up(value: int, alignment: int): int {
    if alignment <= 1 {
        return value
    }
    /* 用减法求余：上一代编译器把 `%` 降级成无符号 div，负数会 #DE */
    var remainder = value - (value / alignment) * alignment
    if remainder == 0 {
        return value
    }
    return value + (alignment - remainder)
}

export function class_declaration_line(class_info: ClassInfo): int {
    if class_info.declaration == nil || class_info.declaration.location == nil {
        return 1
    }
    return class_info.declaration.location.line
}

export function class_declaration_column(class_info: ClassInfo): int {
    if class_info.declaration == nil || class_info.declaration.location == nil {
        return 1
    }
    return class_info.declaration.location.column
}

/* POD 字段的自然宽度：标量取类型宽度，定长数组取 N * sizeof(T) */
export function pod_field_width(type_info: TypeInfo): int {
    if type_info == nil {
        return 8
    }
    if type_info.isNativeArray() {
        var element_width = 8
        if type_info.elementType != nil && type_info.elementType.width > 0 {
            element_width = type_info.elementType.width
        }
        var count = type_info.fixedLength
        if count < 0 {
            count = 0
        }
        return count * element_width
    }
    if type_info.width > 0 {
        return type_info.width
    }
    return 8
}

/* POD 字段的自然对齐：标量等于宽度，定长数组等于元素宽度 */
export function pod_field_alignment(type_info: TypeInfo): int {
    if type_info == nil {
        return 8
    }
    if type_info.isNativeArray() {
        if type_info.elementType != nil && type_info.elementType.width > 0 {
            return type_info.elementType.width
        }
        return 8
    }
    if type_info.width > 0 {
        return type_info.width
    }
    return 8
}

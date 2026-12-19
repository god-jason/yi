/*
 * YI 语义分析：类型系统、符号表、类/结构体布局、泛型单态化、ARC 标注
 */
#ifndef YI_SEMA_H
#define YI_SEMA_H

#include "ast.h"
#include "common.h"
#include "parser.h"

typedef enum TypeKind {
    TY_ERR = 0,
    TY_VOID,
    TY_NIL,
    TY_BOOL,
    TY_INT,         /* width + is_unsigned */
    TY_FLOAT,       /* width 32/64 */
    TY_STRING,
    TY_BYTES,
    TY_ANY,
    TY_PTR,
    TY_FIXED_ARRAY,
    TY_STRUCT,
    TY_ENUM,
    TY_CLASS,
    TY_IFACE,
    TY_FUNC,
    TY_TYPE_PARAM,
} TypeKind;

typedef struct Type Type;
typedef struct Sym Sym;
typedef struct Scope Scope;
typedef struct ClassInfo ClassInfo;
typedef struct Sema Sema;

struct Type {
    TypeKind kind;
    int32_t width;       /* 位宽：整数/浮点 */
    bool is_unsigned;
    Type *elem;          /* Ptr / 固定数组 / Vector<T> / Task<T> */
    Type *elem2;         /* Map<K,V> 的 V */
    int64_t count;       /* 固定数组长度 */
    ClassInfo *cls;      /* struct/enum/class/interface */
    const char *name;    /* 显示名 */
    /* 函数类型 */
    Type **params;
    int32_t nparams;
    Type *ret;
    bool varargs;
    int32_t type_param_index;  /* 泛型参数在实例化中的位置 */
};

typedef enum SymKind {
    SYM_VAR = 0,
    SYM_FUNC,
    SYM_CLASS,
    SYM_STRUCT,
    SYM_ENUM,
    SYM_IFACE,
    SYM_ALIAS,
    SYM_FIELD,
    SYM_METHOD,
    SYM_BUILTIN,
    SYM_MODULE,
    SYM_TYPE_PARAM,
    SYM_ENUM_ITEM,
} SymKind;

typedef struct BuiltinFn {
    const char *cname;   /* 运行时 C 符号 */
    Type *type;
    int32_t nparams;     /* 含 self */
    Type *self;
} BuiltinFn;

struct Sym {
    const char *name;
    SymKind kind;
    Type *type;
    Node *decl;
    Sym *overload_next;
    int32_t slot;         /* 局部变量：相对 rbp 的负偏移；全局：0 */
    bool is_global;
    bool is_const;
    bool is_static;
    int32_t flags;
    void *info;           /* ClassInfo* / FieldInfo* / MethodInfo* / BuiltinFn* */
    Scope *scope;
    Sym *next;
};

struct Scope {
    Map names;
    Scope *parent;
    Node *owner;          /* 所属函数或类声明 */
    int32_t local_bytes;  /* 已分配局部变量字节数 */
};

typedef struct FieldInfo {
    const char *name;
    Type *type;
    Node *decl;
    int32_t offset;       /* 实例内偏移；静态字段为 0 */
    bool is_static;
    bool is_weak;
    int32_t flags;
    Sym *sym;
    ClassInfo *owner;     /* 声明该字段的类（静态字段符号命名用） */
} FieldInfo;

typedef struct MethodInfo {
    const char *name;
    Node *decl;
    Type *fn_type;
    int32_t slot;         /* 虚表槽位，-1 表示非虚 */
    bool is_static;
    bool is_override;
    ClassInfo *owner;
    Sym *sym;
    int32_t iface_slot;   /* 接口方法槽位 */
} MethodInfo;

typedef enum BuiltinClass {
    BI_NONE = 0,
    BI_ARRAY,
    BI_MAP,
    BI_LIST,
    BI_SET,
    BI_BUFFER,
    BI_TASK,
    BI_FILE,
} BuiltinClass;

struct ClassInfo {
    const char *name;
    const char *mangled;
    Node *decl;
    Type *type;
    ClassInfo *parent;
    Vec fields;        /* FieldInfo* */
    Vec methods;       /* MethodInfo*，按虚表槽位顺序（含继承） */
    Vec statics;       /* FieldInfo* */
    Vec ifaces;        /* ClassInfo*（直接实现的接口） */
    Vec iface_ids;     /* int32_t */
    Vec methods_flat;  /* 接口：MethodInfo* 展平 */
    int32_t size;
    int32_t align;
    int32_t vtable_count;
    bool is_struct;
    bool is_iface;
    bool is_builtin;
    bool resolved;
    bool resolving;
    int32_t iface_id;
    BuiltinClass builtin;
    Type *generic_inst;   /* 由泛型实例化产生的类型 */
    Vec type_params;      /* N_TYPE_PARAM* */
    Vec subst_params;     /* Type*，与 type_params 对应 */
};

struct Sema {
    Arena *a;
    SourceFile *sf;
    Diag *diag;
    Scope *global;
    Vec classes;      /* ClassInfo* */
    Vec funcs;        /* Node*：需要生成代码的函数/方法 */
    Vec globals;      /* Node*：全局变量 */
    Vec tests;        /* Node* */
    Map generic_cache;/* 键：mangled -> Node*（实例化后的函数/类声明） */
    Vec instanced;    /* Node* 实例化出的声明（用于继续分析） */
    int32_t next_iface_id;

    Type *t_err, *t_void, *t_nil, *t_bool, *t_string, *t_bytes, *t_any;
    Type *t_i8, *t_i16, *t_i32, *t_i64, *t_u8, *t_u16, *t_u32, *t_u64;
    Type *t_int, *t_uint, *t_f32, *t_f64, *t_isize;

    Scope *cur_scope;
    Node *cur_func;
    ClassInfo *cur_class;
    Type *cur_ret;
    int32_t loop_depth;
    int32_t switch_depth;
    int32_t try_depth;
    Vec tmp_strings;  /* 内部生成的字符串常量 */
    bool in_unsafe;
    int32_t error_count_at;
    int32_t frame_bytes;     /* 当前函数已分配局部变量字节数 */
    int32_t temp_bytes;      /* 当前函数临时对象（装箱/结构体临时）字节数 */
    int32_t string_id;
    const char *module;      /* 当前编译单元模块名（用于符号修饰） */
    Map iface_tabs;          /* 键 "<cls>|<iface>" -> const char* 接口表标签 */
};

/* 类型构造 */
Type *ty_new(Sema *S, TypeKind kind);
Type *ty_prim(Sema *S, TypeKind kind, int32_t width, bool is_unsigned, const char *name);
Type *ty_ptr(Sema *S, Type *elem);
Type *ty_fixed_array(Sema *S, Type *elem, int64_t count);
Type *ty_class(Sema *S, ClassInfo *ci);
bool type_equal(Type *a, Type *b);
bool type_is_numeric(Type *t);
bool type_is_integer(Type *t);
bool type_is_float(Type *t);
bool type_is_object(Type *t);      /* 参与 ARC 的引用类型 */
bool type_is_aggregate(Type *t);   /* 结构体/固定数组，按地址传递 */
bool type_is_nilable(Type *t);
bool type_assignable(Sema *S, Type *dst, Type *src);
int32_t type_size(Type *t);        /* 字节大小 */
int32_t type_align(Type *t);
const char *type_display(Type *t);

/* 语义分析入口 */
Sema *sema_new(Arena *a, SourceFile *sf, bool color);
bool sema_run(Sema *S, Node *program);
ClassInfo *sema_find_class(Sema *S, const char *name);
Type *sema_resolve_type_node(Sema *S, Node *n);
Sym *sema_lookup(Sema *S, Scope *sc, const char *name);
void sema_scope_enter(Sema *S, Node *owner);
void sema_scope_leave(Sema *S);
int32_t sema_class_field_offset(ClassInfo *ci, const char *name);

/* 供代码生成使用的辅助 */
int32_t sema_alloc_slot(Sema *S, int32_t size, int32_t align);
void sema_define_local(Sema *S, Sym *s);
const char *sema_func_symbol(Sema *S, Node *decl);
const char *sema_method_symbol(Sema *S, ClassInfo *ci, Node *m);
const char *sema_dtor_symbol(Sema *S, ClassInfo *ci);
const char *sema_type_code(Sema *S, Type *t);
const char *sema_type_mangle(Sema *S, Type *t);
BuiltinFn *sema_find_builtin_method(Sema *S, Type *recv, const char *name);
BuiltinFn *sema_find_string_method(Sema *S, const char *name);
Node *sema_instantiate_func(Sema *S, Node *decl, Type **args, int32_t nargs);
ClassInfo *sema_analyze_class(Sema *S, ClassInfo *ci);
FieldInfo *sema_class_find_field(ClassInfo *ci, const char *name);
MethodInfo *sema_class_find_method(ClassInfo *ci, const char *name);
bool sema_class_implements(Sema *S, ClassInfo *cls, ClassInfo *iface, Node *at);
const char *sema_iface_table_label(Sema *S, ClassInfo *cls, ClassInfo *iface);
const char *sema_sym_sanitize(Sema *S, const char *s);
MethodInfo *sema_class_find_property(ClassInfo *ci, const char *name, bool want_set);
int64_t sema_const_int(Sema *S, Node *n, bool *ok);
bool sema_is_error_class(ClassInfo *ci);
const char *sema_type_desc_label(Sema *S, ClassInfo *ci);
void sema_check_function(Sema *S, Node *fn, ClassInfo *owner);
Type *sema_expr(Sema *S, Node *e);
void sema_stmt(Sema *S, Node *s);
Type *sema_build_func_type(Sema *S, Node *decl);
Type *sema_array_type(Sema *S, Type *elem);
Type *sema_map_type(Sema *S, Type *k, Type *v);
bool type_assignable(Sema *S, Type *dst, Type *src);
bool sema_assignable_node(Sema *S, Type *dst, Node *src, Type *st);

#endif /* YI_SEMA_H */

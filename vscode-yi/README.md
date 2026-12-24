# YI Language（VS Code 插件）

为 YI 语言提供语法高亮、编码提示、语法分析与代码导航。

## 功能

- **语法高亮**：对齐 `compiler/src/frontend/` 与《YI 语言设计文档 v1.0》的 46 个关键字、上下文关键字（`implements`/`get`/`set`/`init`/`deinit`/`sizeof`）、新类型（`byte`/`float32`/`float64`/`Ptr<T>`/定长数组 `T[N]`）、运算符，以及反引号字符串、跨行字符串、相邻字面量自动拼接与字符字面量
- **编码提示**：关键字与上下文关键字、内置类型、`print/assert/panic`、运行时容器方法（含 `push`）、内置命名空间与标准库模块函数；上下文感知补全当前文档符号、局部变量与参数（含可变参数 `...`）、`this.` 成员；含函数/接口聚合/可变参数/闭包/析构/异常处理等常用代码片段
- **语法分析**：
  - 内置词法/结构检查：未闭合字符串与块注释、非法字符、括号不匹配
  - 调用 `bin/y.exe --emit=check` 获取编译器词法/语法/语义诊断
- **代码导航**：悬停提示（`os.argc`、`Vector.add` 等显示签名与说明）、跳转到定义、签名帮助、查找引用、符号重命名
- **符号大纲**：函数、类、接口、枚举、类方法、全局变量与 `test` 块
- 快捷键 `Ctrl+Shift+Y` 立即检查当前文件

## 安装

```bash
cd vscode-yi
npm install
npm run compile
```

调试：在 VS Code 中打开本目录，按 `F5` 启动扩展开发宿主。

打包：

```bash
npm run package
```

## 配置

| 设置 | 默认值 | 说明 |
| --- | --- | --- |
| `yi.compilerPath` | `bin/y.exe` | 编译器路径，相对工作区根目录或绝对路径 |
| `yi.enableCompilerDiagnostics` | `true` | 是否调用编译器检查 |
| `yi.compilerTimeoutMs` | `5000` | 编译器检查超时 |
| `yi.diagnosticsDelayMs` | `300` | 输入后诊断延迟 |
| `yi.showInternalDiagnostics` | `true` | 是否显示内置词法/结构诊断 |

若工作区不是编译器仓库根目录，请把 `yi.compilerPath` 设为绝对路径。

## 数据源

补全数据来自 `compiler/lexer.y`、`compiler/sema.y`、`modules/runtime/`、`modules/`；
诊断格式与 `compiler/diag.y` 一致：`file:line:col: error[CODE]: message`。

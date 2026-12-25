// ============================================================================
// compiler / backend —— 系统导入表
//
// 目标程序只通过 Windows 系统 DLL 提供的 C 运行时/内核接口与外界交互。
// 第一版固定一组常用导入（后续由 extern 声明自动推导）。
//
// 约定：extern function 的声明名就是导入名（extern "C" 语义）。
// ============================================================================

export class ImportTable {
    /* 内核/系统 API（kernel32.dll）：线程、文件、目录、进程、调试等。
     * 名单与既有编译器保持一致；新增平台接口时在这里补充。
     * （用 if 链而不是静态数组：y2 目前还不支持静态字段的读写。） */
    static isKernelName(name: string): bool {
        if name == "Sleep" || name == "GetCurrentProcessId" || name == "ExitProcess" ||
           name == "GetStdHandle" || name == "WriteFile" || name == "ReadFile" ||
           name == "GetModuleHandleA" || name == "GetCommandLineA" ||
           name == "QueryPerformanceCounter" || name == "QueryPerformanceFrequency" ||
           name == "SetConsoleOutputCP" || name == "SetConsoleCP" ||
           name == "GetConsoleOutputCP" || name == "GetSystemTimeAsFileTime" ||
           name == "GetConsoleMode" || name == "OutputDebugStringA" {
            return true
        }
        if name == "CreateDirectoryA" || name == "RemoveDirectoryA" ||
           name == "DeleteFileA" || name == "GetFileAttributesA" ||
           name == "SetCurrentDirectoryA" || name == "GetCurrentDirectoryA" ||
           name == "GetEnvironmentVariableA" || name == "SetEnvironmentVariableA" ||
           name == "GetTickCount64" || name == "CreateFileA" ||
           name == "SetFilePointer" || name == "SetFilePointerEx" ||
           name == "GetFileSize" || name == "GetFileSizeEx" ||
           name == "MoveFileA" || name == "CopyFileA" || name == "FlushFileBuffers" ||
           name == "FindFirstFileA" || name == "FindNextFileA" || name == "FindClose" {
            return true
        }
        /* 线程与同步（modules/thread、modules/sync） */
        if name == "CreateThread" || name == "WaitForSingleObject" || name == "CloseHandle" ||
           name == "GetCurrentThreadId" || name == "ExitThread" ||
           name == "InitializeCriticalSection" || name == "EnterCriticalSection" ||
           name == "LeaveCriticalSection" || name == "DeleteCriticalSection" ||
           name == "CreateSemaphoreA" || name == "ReleaseSemaphore" ||
           name == "CreateEventA" || name == "SetEvent" || name == "ResetEvent" ||
           name == "TryEnterCriticalSection" || name == "CreateMutexA" ||
           name == "ReleaseMutex" || name == "OpenMutexA" || name == "GetLastError" {
            return true
        }
        /* 调试器所需的调试与进程 API */
        if name == "CreateProcessA" || name == "WaitForDebugEvent" ||
           name == "ContinueDebugEvent" || name == "GetThreadContext" ||
           name == "SetThreadContext" || name == "ReadProcessMemory" ||
           name == "WriteProcessMemory" || name == "OpenThread" ||
           name == "TerminateProcess" || name == "GetExitCodeProcess" ||
           name == "DebugActiveProcessStop" || name == "SuspendThread" ||
           name == "ResumeThread" {
            return true
        }
        return false
    }

    /* C 运行时（msvcrt.dll）：字符串/内存/文件/数字转换 */
    static isRuntimeName(name: string): bool {
        if name == "puts" || name == "printf" || name == "putchar" || name == "fputs" ||
           name == "exit" || name == "abort" {
            return true
        }
        if name == "malloc" || name == "free" || name == "calloc" || name == "realloc" ||
           name == "memcpy" || name == "memmove" || name == "memset" || name == "memcmp" ||
           name == "strlen" || name == "strcmp" || name == "strncmp" || name == "strcpy" ||
           name == "strncpy" || name == "strcat" || name == "strstr" || name == "strchr" ||
           name == "atoi" || name == "atol" || name == "strtol" || name == "strtod" ||
           name == "_itoa" || name == "_i64toa" || name == "_heapchk" {
            return true
        }
        if name == "fopen" || name == "fclose" || name == "fread" || name == "fwrite" ||
           name == "fseek" || name == "ftell" || name == "fflush" || name == "fgetc" ||
           name == "fputc" || name == "fgets" || name == "remove" || name == "rename" ||
           name == "mkdir" || name == "_mkdir" || name == "getenv" || name == "system" ||
           name == "_getcwd" || name == "getcwd" || name == "time" || name == "_time" ||
           name == "_localtime64" || name == "localtime" || name == "_gmtime64" ||
           name == "gmtime" || name == "mktime" || name == "_mktime64" ||
           name == "_putenv_s" || name == "putenv" || name == "_tzset" ||
           name == "strftime" || name == "clock" || name == "_strtime64" {
            return true
        }
        return false
    }

    /* winsock2（modules/net）：需要 ws2_32.dll */
    static isWinsockName(name: string): bool {
        if name == "WSAStartup" || name == "WSACleanup" || name == "socket" ||
           name == "bind" || name == "listen" || name == "accept" ||
           name == "connect" || name == "send" || name == "recv" ||
           name == "closesocket" || name == "htons" || name == "htonl" ||
           name == "inet_addr" || name == "setsockopt" || name == "getsockopt" ||
           name == "shutdown" || name == "sendto" || name == "recvfrom" ||
           name == "getsockname" {
            return true
        }
        return false
    }

    /* 标准库用 c_ 前缀声明与 YI 同名函数冲突的 C 接口（c_free / c_remove ...），
     * 真正导入时必须还原成 C 名字。 */
    static resolveName(name: string): string {
        if name.startsWith("c_") {
            return name.substring(2, name.length - 2)
        }
        return name
    }

    /* 函数名 → 所在 DLL；空串表示不是系统导入（编译器内部符号）。 */
    static dllOf(name: string): string {
        var c_name = ImportTable.resolveName(name)
        if ImportTable.isKernelName(c_name) {
            return "kernel32.dll"
        }
        if ImportTable.isRuntimeName(c_name) {
            return "msvcrt.dll"
        }
        if ImportTable.isWinsockName(c_name) {
            return "ws2_32.dll"
        }
        return ""
    }

    static isImport(name: string): bool {
        return ImportTable.dllOf(name).length > 0
    }
}

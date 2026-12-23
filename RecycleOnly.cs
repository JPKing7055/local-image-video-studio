using System;
using System.IO;
using System.Runtime.InteropServices;

namespace Studio {
    // COM vtable 順序依 shobjidl_core.h。未呼叫的欄位僅保留位置。
    [ComImport, Guid("947AAB5F-0A5C-4C13-B4D6-4BF7836FC9F8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IFileOperation {
        void Advise(); void Unadvise();
        void SetOperationFlags(uint flags);
        void SetProgressMessage(); void SetProgressDialog(); void SetProperties(); void SetOwnerWindow();
        void ApplyPropertiesToItem(); void ApplyPropertiesToItems();
        void RenameItem(); void RenameItems(); void MoveItem(); void MoveItems(); void CopyItem(); void CopyItems();
        void DeleteItem(IntPtr item, IRecycleSink sink);
        void DeleteItems(); void NewItem();
        void PerformOperations();
        void GetAnyOperationsAborted([MarshalAs(UnmanagedType.Bool)] out bool aborted);
    }

    [ComVisible(true), Guid("04B0F1A7-9490-44BC-96E1-4296A31252E2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IRecycleSink {
        void StartOperations();
        void FinishOperations(int result);
        void PreRenameItem(uint flags, IntPtr item, IntPtr name);
        void PostRenameItem(uint flags, IntPtr item, IntPtr name, int hr, IntPtr result);
        void PreMoveItem(uint flags, IntPtr item, IntPtr folder, IntPtr name);
        void PostMoveItem(uint flags, IntPtr item, IntPtr folder, IntPtr name, int hr, IntPtr result);
        void PreCopyItem(uint flags, IntPtr item, IntPtr folder, IntPtr name);
        void PostCopyItem(uint flags, IntPtr item, IntPtr folder, IntPtr name, int hr, IntPtr result);
        [PreserveSig] int PreDeleteItem(uint flags, IntPtr item);
        void PostDeleteItem(uint flags, IntPtr item, int hr, IntPtr result);
        void PreNewItem(uint flags, IntPtr folder, IntPtr name);
        void PostNewItem(uint flags, IntPtr folder, IntPtr name, IntPtr template, uint attributes, int hr, IntPtr result);
        void UpdateProgress(uint total, uint done);
        void ResetTimer(); void PauseTimer(); void ResumeTimer();
    }

    [ComVisible(true), ClassInterface(ClassInterfaceType.None)]
    public sealed class RecycleOnly : IRecycleSink {
        const uint TSF_DELETE_RECYCLE_IF_POSSIBLE = 0x80;
        const uint FOFX_RECYCLEONDELETE = 0x80000, FOFX_EARLYFAILURE = 0x100000;
        const uint Silent = 4, NoConfirmation = 16, NoErrorUI = 0x400, NoConnectedElements = 0x2000;
        const int Abort = unchecked((int)0x80004004);
        bool accepted, completed;

        [DllImport("shell32.dll", CharSet=CharSet.Unicode, ExactSpelling=true, PreserveSig=false)]
        static extern void SHCreateItemFromParsingName(string path, IntPtr context, ref Guid iid,
            out IntPtr item);

        public static void Send(string path) {
            if (!File.Exists(path) || !Path.IsPathFullyQualified(path) ||
                (File.GetAttributes(path) & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0 ||
                new DriveInfo(Path.GetPathRoot(path)).DriveType != DriveType.Fixed)
                throw new IOException("此檔案無法安全回收。");

            var iid = new Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE");
            IntPtr item = IntPtr.Zero;
            var cls = Type.GetTypeFromCLSID(new Guid("3AD05575-8857-4850-9277-11B85BDB8E09"), true);
            var op = (IFileOperation)Activator.CreateInstance(cls);
            try {
                SHCreateItemFromParsingName(path, IntPtr.Zero, ref iid, out item);
                var sink = new RecycleOnly();
                op.SetOperationFlags(FOFX_RECYCLEONDELETE | FOFX_EARLYFAILURE |
                    Silent | NoConfirmation | NoErrorUI | NoConnectedElements);
                op.DeleteItem(item, sink);
                op.PerformOperations();
                op.GetAnyOperationsAborted(out bool aborted);
                if (aborted || !sink.completed || File.Exists(path))
                    throw new IOException("Windows 未確認檔案已回收。");
            } finally {
                if (item != IntPtr.Zero) Marshal.Release(item);
                Marshal.ReleaseComObject(op);
            }
        }

        // Windows 若要改成直接刪除，必須在實際操作前拒絕。
        public int PreDeleteItem(uint flags, IntPtr item) {
            accepted = (flags & TSF_DELETE_RECYCLE_IF_POSSIBLE) != 0;
            return accepted ? 0 : Abort;
        }
        public void PostDeleteItem(uint flags, IntPtr item, int hr, IntPtr result) {
            completed = accepted && hr >= 0 && result != IntPtr.Zero;
        }
        public void StartOperations() {}
        public void FinishOperations(int result) {}
        public void PreRenameItem(uint flags, IntPtr item, IntPtr name) {}
        public void PostRenameItem(uint flags, IntPtr item, IntPtr name, int hr, IntPtr result) {}
        public void PreMoveItem(uint flags, IntPtr item, IntPtr folder, IntPtr name) {}
        public void PostMoveItem(uint flags, IntPtr item, IntPtr folder, IntPtr name, int hr, IntPtr result) {}
        public void PreCopyItem(uint flags, IntPtr item, IntPtr folder, IntPtr name) {}
        public void PostCopyItem(uint flags, IntPtr item, IntPtr folder, IntPtr name, int hr, IntPtr result) {}
        public void PreNewItem(uint flags, IntPtr folder, IntPtr name) {}
        public void PostNewItem(uint flags, IntPtr folder, IntPtr name, IntPtr template, uint attributes, int hr, IntPtr result) {}
        public void UpdateProgress(uint total, uint done) {}
        public void ResetTimer() {}
        public void PauseTimer() {}
        public void ResumeTimer() {}
    }
}

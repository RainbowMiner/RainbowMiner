using System;
using System.Runtime.InteropServices;
namespace PInvoke.Win32 {
    // PCI bus numbers of the physical GPUs NvAPI enumerates. nvidiaInspector addresses a card by its
    // position in that list, so a card missing from it shifts every later index.
    public static class NvApi {
        [DllImport("nvapi64.dll", EntryPoint = "nvapi_QueryInterface", CallingConvention = CallingConvention.Cdecl)]
        private static extern IntPtr QueryInterface64(uint id);
        [DllImport("nvapi.dll", EntryPoint = "nvapi_QueryInterface", CallingConvention = CallingConvention.Cdecl)]
        private static extern IntPtr QueryInterface32(uint id);

        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate int NoArgsDelegate();
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate int EnumPhysicalGPUsDelegate([In, Out] IntPtr[] handles, out uint count);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate int GetBusIdDelegate(IntPtr handle, out uint busId);

        private const uint ID_Initialize       = 0x0150E828;
        private const uint ID_Unload           = 0xD22BDD7E;
        private const uint ID_EnumPhysicalGPUs = 0xE5AC921F;
        private const uint ID_GPU_GetBusId     = 0x1BE0B8E5;
        private const int  MaxPhysicalGPUs     = 64;

        private static readonly object Sync = new object();

        private static Delegate GetFunction(uint id, Type type) {
            IntPtr ptr = IntPtr.Size == 8 ? QueryInterface64(id) : QueryInterface32(id);
            return ptr == IntPtr.Zero ? null : Marshal.GetDelegateForFunctionPointer(ptr, type);
        }

        // One bus number per GPU in NvAPI order; null when NvAPI is not available or an answer is incomplete.
        // NvAPI is initialized and unloaded on every call, so the list is as fresh as the one a newly
        // started nvidiaInspector sees.
        public static int[] GetBusIds() {
            lock (Sync) {
                try {
                    NoArgsDelegate initialize = (NoArgsDelegate)GetFunction(ID_Initialize, typeof(NoArgsDelegate));
                    if (initialize == null || initialize() != 0) return null;
                    try {
                        EnumPhysicalGPUsDelegate enumGpus = (EnumPhysicalGPUsDelegate)GetFunction(ID_EnumPhysicalGPUs, typeof(EnumPhysicalGPUsDelegate));
                        GetBusIdDelegate getBusId = (GetBusIdDelegate)GetFunction(ID_GPU_GetBusId, typeof(GetBusIdDelegate));
                        if (enumGpus == null || getBusId == null) return null;
                        IntPtr[] handles = new IntPtr[MaxPhysicalGPUs];
                        uint count;
                        if (enumGpus(handles, out count) != 0 || count > MaxPhysicalGPUs) return null;
                        int[] result = new int[count];
                        for (int i = 0; i < count; i++) {
                            uint busId;
                            if (getBusId(handles[i], out busId) != 0) return null;
                            result[i] = (int)busId;
                        }
                        return result;
                    } finally {
                        NoArgsDelegate unload = (NoArgsDelegate)GetFunction(ID_Unload, typeof(NoArgsDelegate));
                        if (unload != null) unload();
                    }
                } catch {
                    return null;
                }
            }
        }
    }
}

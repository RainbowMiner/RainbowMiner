using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
namespace PInvoke.Win32 {
    public static class UserInput {
        [DllImport("user32.dll", SetLastError=false)]
        private static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);
        // GetLastInputInfo reports in GetTickCount time. Environment.TickCount is a different clock
        // since .NET 11 (it no longer counts sleep and hibernation), so read GetTickCount directly.
        [DllImport("kernel32.dll")]
        private static extern uint GetTickCount();
        [StructLayout(LayoutKind.Sequential)]
        private struct LASTINPUTINFO {
            public uint cbSize;
            public uint dwTime;
        }
        private static uint LastInputTickCount {
            get {
                LASTINPUTINFO lii = new LASTINPUTINFO();
                lii.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
                GetLastInputInfo(ref lii);
                return lii.dwTime;
            }
        }
        public static DateTime LastInput {
            get {
                return DateTime.UtcNow.Subtract(IdleTime);
            }
        }
        public static TimeSpan IdleTime {
            get {
                // unsigned subtraction stays correct across the 49.7 day wrap of the tick counter
                return TimeSpan.FromMilliseconds(unchecked(GetTickCount() - LastInputTickCount));
            }
        }
        public static int LastInputTicks {
            get {
                return unchecked((int)LastInputTickCount);
            }
        }
    }
}
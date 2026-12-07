namespace YCloud
{
    internal static class CloudNames
    {
#if YCLOUD_LAYER_TEST
        internal const string Draw = "YUILAYERTEST2";
        internal const string Grip = "YUILAYERTEST2GRIP";
        internal const string RecordPrefix = "YCLOUDLAYERTEST2_";
        internal const string RegistryPath = @"Software\YCloudLayerTest2";
#elif YCLOUD_PROPERTY_TEST
        internal const string Draw = "YUIPROPTEST";
        internal const string Grip = "YUIPROPTESTGRIP";
        internal const string RecordPrefix = "YCLOUDPROPTEST_";
        internal const string RegistryPath = @"Software\YCloudPropertyTest";
#else
        internal const string Draw = "YUI";
        internal const string Grip = "YCLOUDGRIP";
        internal const string RecordPrefix = "YCLOUD_";
        internal const string RegistryPath = @"Software\YCloud";
#endif
    }
}

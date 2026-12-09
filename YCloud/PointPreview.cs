using System;
using Autodesk.AutoCAD.EditorInput;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.GraphicsInterface;

namespace YCloud
{
    internal sealed class PointPreview : DrawJig
    {
        internal const string RefreshKeyword = "YCloudRefresh";
        private readonly string prompt;
        private readonly Action<WorldGeometry, Point3d> draw;
        private readonly Action<WorldDraw, Point3d> drawWorld;
        private readonly Action<Point3d> pointChanged;
        private bool sampled;
        internal Point3d Point { get; private set; }
        internal bool EnableRefresh { get; set; }
        internal bool RefreshRequested { get; private set; }

        internal PointPreview(string prompt, Action<WorldGeometry, Point3d> draw = null,
            Action<WorldDraw, Point3d> drawWorld = null, Action<Point3d> pointChanged = null)
        {
            this.prompt = prompt;
            this.draw = draw;
            this.drawWorld = drawWorld;
            this.pointChanged = pointChanged;
        }

        protected override SamplerStatus Sampler(JigPrompts prompts)
        {
            var options = new JigPromptPointOptions(prompt)
            {
                // 矩形对角和版次标注都要允许斜向取点。这里也不能传 BasePoint，
                // 因为带基点的 Jig 取点会强制遵循 ORTHOMODE。
                UseBasePoint = false,
                UserInputControls = UserInputControls.Accept3dCoordinates | UserInputControls.NullResponseAccepted
            };
            if (EnableRefresh)
                AddRefreshKeyword(options);
            PromptPointResult result = prompts.AcquirePoint(options);
            RefreshRequested = EnableRefresh && result.Status == PromptStatus.Keyword;
            if (result.Status != PromptStatus.OK)
                return SamplerStatus.Cancel;
            if (sampled && Point.IsEqualTo(result.Value))
                return SamplerStatus.NoChange;
            sampled = true;
            Point = result.Value;
            pointChanged?.Invoke(Point);
            return SamplerStatus.OK;
        }

        internal static void AddRefreshKeyword(PromptOptions options)
        {
            options.AppendKeywordsToMessage = false;
            options.Keywords.Add(RefreshKeyword, RefreshKeyword, RefreshKeyword, false, true);
        }

        protected override bool WorldDraw(WorldDraw worldDraw)
        {
            if (sampled && worldDraw.Geometry != null)
            {
                draw?.Invoke(worldDraw.Geometry, Point);
                drawWorld?.Invoke(worldDraw, Point);
            }
            return true;
        }
    }
}

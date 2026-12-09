// 2026-12-07。这个可执行测试只记录插件发出的图形调用，不加载 CAD，不模拟原生渲染器。
using System;
using System.Collections.Generic;
using System.Linq;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.GraphicsInterface;

namespace Autodesk.AutoCAD.Runtime { public class RXObject { } }

namespace Autodesk.AutoCAD.Geometry
{
    public readonly struct Vector3d
    {
        public readonly double X, Y, Z;
        public Vector3d(double x, double y, double z = 0) { X = x; Y = y; Z = z; }
        public double LengthSqrd => X * X + Y * Y + Z * Z;
        public static Vector3d operator +(Vector3d a, Vector3d b) => new Vector3d(a.X + b.X, a.Y + b.Y, a.Z + b.Z);
        public static Vector3d operator /(Vector3d v, double factor) => new Vector3d(v.X / factor, v.Y / factor, v.Z / factor);
    }
    public readonly struct Point3d
    {
        public readonly double X, Y, Z;
        public Point3d(double x, double y, double z = 0) { X = x; Y = y; Z = z; }
        public static Point3d operator +(Point3d p, Vector3d v) => new Point3d(p.X + v.X, p.Y + v.Y, p.Z + v.Z);
        public static Vector3d operator -(Point3d a, Point3d b) => new Vector3d(a.X - b.X, a.Y - b.Y, a.Z - b.Z);
        public Point3d TransformBy(Matrix3d matrix) => matrix.Apply(this);
    }
    public readonly struct Vector2d
    {
        public readonly double X, Y;
        public Vector2d(double x, double y) { X = x; Y = y; }
        public double Length => Math.Sqrt(X * X + Y * Y);
        public static Vector2d operator *(Vector2d v, double factor) => new Vector2d(v.X * factor, v.Y * factor);
    }
    public readonly struct Point2d
    {
        public readonly double X, Y;
        public Point2d(double x, double y) { X = x; Y = y; }
        public static Point2d operator +(Point2d p, Vector2d v) => new Point2d(p.X + v.X, p.Y + v.Y);
        public static Vector2d operator -(Point2d a, Point2d b) => new Vector2d(a.X - b.X, a.Y - b.Y);
    }
    public readonly struct Matrix3d
    {
        private readonly double[] values;
        public Matrix3d(double x, double y, bool rotate = false) =>
            values = new double[] { rotate ? 0 : 1, rotate ? -1 : 0, 0, x, rotate ? 1 : 0,
                rotate ? 0 : 1, 0, y, 0, 0, 1, 0, 0, 0, 0, 1 };
        public double this[int r, int c] => values[4 * r + c];
        public static Matrix3d Displacement(Vector3d v) => new Matrix3d(v.X, v.Y);
        // 几何样本在 XY 平面；外层参照的旋转另外检验。
        public static Matrix3d WorldToPlane(Vector3d normal) => new Matrix3d(0, 0);
        public static Matrix3d PlaneToWorld(Vector3d normal) => new Matrix3d(0, 0);
        public Point3d Apply(Point3d p) => new Point3d(this[0, 0]*p.X + this[0, 1]*p.Y + this[0, 3],
            this[1, 0]*p.X + this[1, 1]*p.Y + this[1, 3], p.Z);
    }
    public sealed class Point3dCollection : List<Point3d>, IDisposable
    {
        public Point3dCollection(Point3d[] points) : base(points) { }
        public void Dispose() { }
    }
}

namespace Autodesk.AutoCAD.DatabaseServices
{
    public readonly struct ObjectId
    {
        internal readonly int Number;
        public Database Database { get; }
        public ObjectId(Database db, int id) { Database = db; Number = id; }
        public bool IsNull => Database == null;
        public bool IsValid => !IsNull;
        public bool IsErased => false;
        public override int GetHashCode() => Number;
        public override bool Equals(object other) => other is ObjectId id && id == this;
        public static bool operator ==(ObjectId a, ObjectId b) => a.Database == b.Database && a.Number == b.Number;
        public static bool operator !=(ObjectId a, ObjectId b) => !(a == b);
    }
    public sealed class Database
    {
        internal readonly Dictionary<ObjectId, Entity> Entities = new Dictionary<ObjectId, Entity>();
        public Database TransactionManager => this;
        public Transaction StartOpenCloseTransaction() => new Transaction(this);
    }
    public enum OpenMode { ForRead }
    public sealed class Transaction : IDisposable
    {
        private readonly Database db;
        internal Transaction(Database db) => this.db = db;
        public object GetObject(ObjectId id, OpenMode mode) => db.Entities[id];
        public void Dispose() { }
    }
    public class Entity : Drawable
    {
        public ObjectId ObjectId, OwnerId;
        public int LayerId, EntityColor;
        internal Point3d Position;
    }
    public sealed class BlockReference : Entity { public bool IsDynamicBlock { get; set; } public ObjectId BlockTableRecord; public Matrix3d BlockTransform; }
    public sealed class Line : Entity { public Point3d StartPoint, EndPoint; public Vector3d Normal; }
    public sealed class Polyline : Entity
    {
        internal Point3d[] Vertices;
        internal Point3d ClosestPoint { get; set; }
        public int NumberOfVertices => Vertices.Length;
        public Vector3d Normal => new Vector3d(0, 0, 1);
        public Point3d GetPoint3dAt(int i) => Vertices[i];
        public Point3d GetClosestPointTo(Point3d target, bool extend) => ClosestPoint;
    }
    public enum AttachmentPoint { BottomLeft, BottomCenter, BottomRight }
    public sealed class MText : Entity
    {
        public AttachmentPoint Attachment;
        public double ActualWidth, TextHeight;
        public Point3d Location => Position;
    }
}

namespace Autodesk.AutoCAD.GraphicsInterface
{
    public class Drawable : Runtime.RXObject { }
    public class DrawableOverrule
    {
        protected void SetCustomFilter() { }
        public virtual bool IsApplicable(Runtime.RXObject subject) => false;
        public virtual bool WorldDraw(Drawable d, WorldDraw w) { w.NativeFallback = true; return false; }
    }
    public sealed class WorldDraw
    {
        public readonly WorldGeometry Geometry = new WorldGeometry();
        public readonly Traits SubEntityTraits = new Traits();
        public bool NativeFallback;
    }
    public sealed class Traits { public int Layer, TrueColor; }
    public sealed class WorldGeometry
    {
        internal readonly Stack<Matrix3d> Transform = new Stack<Matrix3d>();
        internal readonly List<Point3d> Points = new List<Point3d>();
        internal readonly List<Entity> Retained = new List<Entity>();
        internal Entity ThrowOn;
        private Point3d World(Point3d p) => Transform.Aggregate(p, (v, matrix) => matrix.Apply(v));
        public bool PushModelTransform(Matrix3d matrix) { Transform.Push(matrix); return true; }
        public void PopModelTransform() => Transform.Pop();
        public void Draw(Entity e)
        {
            if (e == ThrowOn) throw new InvalidOperationException("模拟 CAD 显示中止");
            if (e.ObjectId.IsNull || e.ObjectId.Database.Entities[e.ObjectId] != e)
                throw new InvalidOperationException("图形缓存收到了临时 Entity");
            Retained.Add(e);
            Points.Add(World(e.Position));
        }
        public void Polyline(Point3dCollection p, Vector3d normal, IntPtr marker) => Points.AddRange(p.Select(World));
    }
}

namespace YCloud
{
    internal static class StretchDiagnostics
    {
        internal static string LastStage;
        internal static bool Catchable(Exception e) => e is InvalidOperationException;
        internal static void Log(string stage, Exception e) => LastStage = stage;
        internal static void Phase(Database db, string stage) { }
    }
}

using Godot;

public partial class Sharp : SharpBase
{
    [Export] public Godot.Collections.Array<Button> Items { get; set; } = new();
    [Export] public NodePath Plain { get; set; }
}

// Compiles every library's C# together and runs the layout checks.

using System.Reflection;

static class Test
{
    static int Main()
    {
        var checks = 0;
        foreach (var t in typeof(Test).Assembly.GetTypes())
        {
            if (t.Name != "Globals") continue;
            var check = t.GetMethod("CheckLayouts", BindingFlags.Public | BindingFlags.Static);
            if (check == null) continue;
            check.Invoke(null, null);
            checks++;
        }
        return checks > 0 ? 0 : 1;
    }
}

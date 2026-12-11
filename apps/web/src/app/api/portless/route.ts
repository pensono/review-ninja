import { discoverPortlessPages } from "@/lib/server/portless";

export async function GET(request: Request) {
  const { searchParams } = new URL(request.url);
  const folder = searchParams.get("folder");
  const repos = searchParams.getAll("repo").filter(Boolean);
  const branch = searchParams.get("branch");

  const pages = await discoverPortlessPages({ folder, repos, branch });
  return Response.json({ pages }, { headers: { "Cache-Control": "no-store" } });
}

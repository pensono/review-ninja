import { fetchInboxSection, isInboxSectionId } from "@/lib/github/pull";
import { authorized, errorResponse } from "@/lib/server/http";

export async function GET(request: Request, ctx: RouteContext<"/api/inbox/[section]">) {
  const { section } = await ctx.params;
  if (!isInboxSectionId(section)) return errorResponse("Unknown inbox section", 404);
  return authorized(request, async (token) => Response.json(await fetchInboxSection(token, section)));
}

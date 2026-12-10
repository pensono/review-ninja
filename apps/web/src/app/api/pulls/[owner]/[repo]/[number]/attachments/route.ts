import { MAX_IMAGE_BYTES } from "@/lib/attachments";
import { uploadAttachment } from "@/lib/github/attachments";
import { authorized, errorResponse, parsePullRef } from "@/lib/server/http";

export async function POST(
  request: Request,
  ctx: RouteContext<"/api/pulls/[owner]/[repo]/[number]/attachments">,
) {
  const ref = parsePullRef(await ctx.params);
  if (!ref) return errorResponse("Invalid pull request reference", 400);

  let form: FormData;
  try {
    form = await request.formData();
  } catch {
    return errorResponse("Expected multipart/form-data with an image file", 400);
  }

  const entry = form.get("file");
  if (!(entry instanceof File)) {
    return errorResponse("Missing image file", 400);
  }
  if (entry.size === 0) {
    return errorResponse("The image file is empty.", 400);
  }
  if (entry.size > MAX_IMAGE_BYTES) {
    return errorResponse("Image exceeds GitHub's 10 MB limit.", 413);
  }

  const data = new Uint8Array(await entry.arrayBuffer());
  const filename = entry.name || "screenshot.png";
  const contentType = entry.type || undefined;

  return authorized(request, async (token) => {
    const result = await uploadAttachment(token, ref, { filename, contentType, data });
    return Response.json(result, { status: 201 });
  });
}

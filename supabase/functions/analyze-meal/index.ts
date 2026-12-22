// 拍卡记 SnapCal · Supabase Edge Function: analyze-meal
//
// 接收客户端压缩后的餐食图片（base64）与可选补充文字，转发给 Gemini Flash 或 OpenAI，
// 校验并归一化模型返回的 JSON，让 API Key 只保存在服务端，不会打进客户端。
//
// 部署步骤：
//   supabase functions deploy analyze-meal
//   supabase secrets set VISION_PROVIDER=gemini GEMINI_API_KEY=你的Key
//   supabase secrets set GEMINI_MODEL=gemini-2.5-flash   # 可选，默认即为该值
//
// 环境变量：
//   VISION_PROVIDER = gemini（默认）| openai
//   GEMINI_API_KEY  / OPENAI_API_KEY
//   GEMINI_MODEL    （默认 gemini-2.5-flash）
//   OPENAI_MODEL    （默认 gpt-4o-mini）
//
// 请求体（JSON）：
//   { mode: "analyze", imageBase64, mimeType, mealTypeLabel, note }
//   { mode: "refine", previous, instruction, mealTypeLabel, note, imageBase64?, mimeType? }
// 响应体：AnalysisResult JSON（items / total_* / confidence / health_tip / note / engine）。

import "jsr:@supabase/functions-js/edge-runtime.d.ts";

const corsHeaders: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const DEFAULT_GEMINI_MODEL = "gemini-2.5-flash";
const DEFAULT_OPENAI_MODEL = "gpt-4o-mini";
// 约 6.5 MB 原图；客户端压到 1024px / JPEG 0.7 后通常远小于此值。
const MAX_BASE64_LENGTH = 9_000_000;

interface AnalyzeRequest {
  mode?: "analyze" | "refine";
  imageBase64?: string;
  mimeType?: string;
  mealTypeLabel?: string;
  note?: string;
  instruction?: string;
  previous?: unknown;
}

interface FoodItemOut {
  name: string;
  portion_grams: number;
  calories: number;
  protein: number;
  carbs: number;
  fat: number;
  confidence: number;
}

interface AnalysisOut {
  items: FoodItemOut[];
  total_calories: number;
  total_protein: number;
  total_carbs: number;
  total_fat: number;
  confidence: number;
  health_tip: string;
  note: string;
  engine: string;
}

class HttpError extends Error {
  status: number;

  constructor(status: number, message: string) {
    super(message);
    this.status = status;
    this.name = "HttpError";
  }
}

const JSON_SCHEMA = `{
  "items": [
    {
      "name": "菜品或食物名称",
      "portion_grams": 150,
      "calories": 280,
      "protein": 12.5,
      "carbs": 8.0,
      "fat": 22.0,
      "confidence": 0.8
    }
  ],
  "total_calories": 280,
  "total_protein": 12.5,
  "total_carbs": 8.0,
  "total_fat": 22.0,
  "confidence": 0.8,
  "health_tip": "一句不超过 30 个汉字的健康建议",
  "note": "可选：一句话说明估算中最不确定的地方"
}`;

const RULES = `请严格遵守以下规则：
1. 只输出一个合法的 JSON 对象，不要输出 Markdown 代码块、注释或任何额外文字。
2. 先识别画面中可见的主食、菜肴、饮品等；按「一道菜一项」拆分 items，不要把整餐合成一项，也不要把同一道菜拆得过碎。
3. 中餐和外卖常有隐形烹调油：若菜品明显经过煎、炒、炸、红烧，即使看不到油，也要估算烹调油，并作为独立一项输出（name 为「烹调油（估算）」），除非用户说明「少油 / 清淡 / 水煮 / 清蒸」等。清蒸、水煮、凉拌类菜品不要额外加油。
4. 份量以克（g）为单位估算；用户补充文字（如「少油」「米饭减半」「只吃一半」「外食重油」）必须体现在估算结果里。
5. 热量与三大营养素需符合营养学常识（蛋白质、碳水约 4 kcal/g，脂肪约 9 kcal/g）；total_* 必须等于各 item 之和（四舍五入后误差不超过 1）。
6. confidence 为 0–1 的小数，表示对整体估算的把握；画面模糊、份量难判断或菜品复杂时应更低（例如 0.5–0.7）。
7. health_tip 是一句不超过 30 个汉字、具体可执行的健康建议，语气友好，不要做医疗诊断。
8. note 为可选字段，用一句话说明估算中最不确定的地方。
9. 所有数值字段必须是数字，不要带单位或百分号。`;

function buildAnalyzePrompt(mealTypeLabel: string, note: string): string {
  return (
    "你是一位严谨的营养师兼图像识别专家。请根据这张餐食照片，估算其中每道菜/每种食物的份量与营养素。\n\n" +
    `【餐次】${mealTypeLabel}\n` +
    `【用户补充】${note || "（无）"}\n\n` +
    `${RULES}\n\n` +
    "输出 JSON 结构（严格遵守字段名与层级）：\n" +
    JSON_SCHEMA
  );
}

function buildRefinePrompt(
  mealTypeLabel: string,
  previous: unknown,
  instruction: string,
  note: string,
): string {
  return (
    "你是一位严谨的营养师兼图像识别专家。你之前已经对这张餐食照片给出了一版估算，现在用户提出了新的要求或修正，请你重新估算。\n\n" +
    `【餐次】${mealTypeLabel}\n` +
    `【用户最初的补充】${note || "（无）"}\n` +
    `【上一版估算 JSON】\n${JSON.stringify(previous, null, 2)}\n` +
    `【用户的新要求】${instruction}\n\n` +
    "请在上一版的基础上，按用户的新要求调整菜品、份量或烹调方式，其余合理部分可以保留。\n" +
    "无论是否有图片，都输出一份完整的新 JSON（结构与上一版相同）。\n\n" +
    `${RULES}\n\n` +
    "输出 JSON 结构（严格遵守字段名与层级）：\n" +
    JSON_SCHEMA
  );
}

function extractJsonObject(rawText: string): string {
  let text = rawText.trim();
  if (!text) return text;
  const fence = /```(?:json|JSON)?\s*([\s\S]*?)\s*```/g;
  let match: RegExpExecArray | null = fence.exec(text);
  while (match !== null) {
    const inner = (match[1] ?? "").trim();
    if (inner.includes("{")) {
      text = inner;
      break;
    }
    match = fence.exec(text);
  }
  const start = text.indexOf("{");
  const end = text.lastIndexOf("}");
  if (start >= 0 && end > start) {
    return text.slice(start, end + 1).trim();
  }
  return text;
}

function parseJsonObject(rawText: string): Record<string, unknown> {
  const cleaned = extractJsonObject(rawText);
  if (!cleaned) throw new HttpError(502, "模型返回为空");
  let parsed: unknown;
  try {
    parsed = JSON.parse(cleaned);
  } catch {
    throw new HttpError(502, "模型返回的内容不是有效的 JSON");
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new HttpError(502, "模型返回的 JSON 不是对象");
  }
  return parsed as Record<string, unknown>;
}

function toNumber(value: unknown, fallback = 0): number {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  if (typeof value === "string") {
    const parsed = Number(value.replace(/[^0-9eE+\-.]/g, ""));
    if (Number.isFinite(parsed)) return parsed;
  }
  return fallback;
}

function clamp(value: number, min: number, max: number): number {
  return Math.min(max, Math.max(min, value));
}

function roundTo(value: number, digits = 1): number {
  const factor = 10 ** digits;
  return Math.round(value * factor) / factor;
}

function normalizeConfidence(value: unknown, fallback = 0.75): number {
  let num = toNumber(value, fallback);
  if (num > 100) num = 100;
  if (num > 1) num = num / 100;
  return Math.round(clamp(num, 0, 1) * 100) / 100;
}

function normalizeAnalysis(
  raw: Record<string, unknown>,
  engine: string,
): AnalysisOut {
  const rawItems = Array.isArray(raw.items) ? raw.items : [];
  const items: FoodItemOut[] = [];

  for (const entry of rawItems) {
    if (!entry || typeof entry !== "object") continue;
    const obj = entry as Record<string, unknown>;
    const name = String(obj.name ?? obj.food ?? obj.dish ?? "").trim();
    if (!name) continue;

    const protein = roundTo(Math.max(0, toNumber(obj.protein, 0)), 1);
    const carbs = roundTo(
      Math.max(0, toNumber(obj.carbs ?? obj.carbohydrates, 0)),
      1,
    );
    const fat = roundTo(Math.max(0, toNumber(obj.fat, 0)), 1);
    const rawCalories = obj.calories ?? obj.kcal ?? obj.energy;
    const calories = rawCalories === undefined || rawCalories === null
      ? Math.round(protein * 4 + carbs * 4 + fat * 9)
      : Math.round(Math.max(0, toNumber(rawCalories, 0)));

    items.push({
      name,
      portion_grams: roundTo(
        Math.max(0, toNumber(obj.portion_grams ?? obj.portionGrams ?? obj.grams, 0)),
        1,
      ),
      calories,
      protein,
      carbs,
      fat,
      confidence: normalizeConfidence(obj.confidence, 0.8),
    });
  }

  if (items.length === 0) {
    const fallbackCalories = toNumber(
      raw.total_calories ?? raw.totalCalories,
      0,
    );
    if (fallbackCalories <= 0) {
      throw new HttpError(502, "模型未返回有效的菜品数据");
    }
    items.push({
      name: "综合估算",
      portion_grams: 0,
      calories: Math.round(fallbackCalories),
      protein: roundTo(Math.max(0, toNumber(raw.total_protein ?? raw.totalProtein, 0)), 1),
      carbs: roundTo(Math.max(0, toNumber(raw.total_carbs ?? raw.totalCarbs, 0)), 1),
      fat: roundTo(Math.max(0, toNumber(raw.total_fat ?? raw.totalFat, 0)), 1),
      confidence: normalizeConfidence(raw.confidence, 0.6),
    });
  }

  const totalCalories = Math.round(
    items.reduce((sum, item) => sum + item.calories, 0),
  );
  const totalProtein = roundTo(
    items.reduce((sum, item) => sum + item.protein, 0),
    1,
  );
  const totalCarbs = roundTo(
    items.reduce((sum, item) => sum + item.carbs, 0),
    1,
  );
  const totalFat = roundTo(
    items.reduce((sum, item) => sum + item.fat, 0),
    1,
  );

  const healthTip = String(
    raw.health_tip ?? raw.healthTip ?? raw.tip ?? raw.advice ?? "",
  ).trim().slice(0, 80);
  const note = String(raw.note ?? raw.remark ?? "").trim().slice(0, 160);

  return {
    items,
    total_calories: totalCalories,
    total_protein: totalProtein,
    total_carbs: totalCarbs,
    total_fat: totalFat,
    confidence: normalizeConfidence(raw.confidence, 0.75),
    health_tip: healthTip,
    note,
    engine,
  };
}

function extractErrorMessage(text: string): string {
  try {
    const data = JSON.parse(text) as {
      error?: { message?: string } | string;
      message?: string;
    };
    if (data.error && typeof data.error === "object" && data.error.message) {
      return data.error.message;
    }
    if (typeof data.error === "string" && data.error) return data.error;
    if (typeof data.message === "string" && data.message) return data.message;
  } catch {
    // 非 JSON 响应，直接截取文本。
  }
  return text.slice(0, 200) || "未知错误";
}

async function callGemini(
  prompt: string,
  imageBase64: string,
  mimeType: string,
): Promise<string> {
  const apiKey = Deno.env.get("GEMINI_API_KEY")?.trim();
  if (!apiKey) {
    throw new HttpError(500, "服务端未配置 GEMINI_API_KEY，请联系管理员或切换识别引擎");
  }
  const model = (Deno.env.get("GEMINI_MODEL") ?? DEFAULT_GEMINI_MODEL).trim() ||
    DEFAULT_GEMINI_MODEL;

  const parts: Record<string, unknown>[] = [{ text: prompt }];
  if (imageBase64) {
    parts.push({
      inline_data: { mime_type: mimeType, data: imageBase64 },
    });
  }

  const response = await fetch(
    `https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent?key=${
      encodeURIComponent(apiKey)
    }`,
    {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        contents: [{ role: "user", parts }],
        generationConfig: {
          temperature: 0.2,
          maxOutputTokens: 2048,
          responseMimeType: "application/json",
        },
      }),
    },
  );

  const text = await response.text();
  if (!response.ok) {
    throw new HttpError(
      502,
      `Gemini 请求失败（${response.status}）：${extractErrorMessage(text)}`,
    );
  }

  let data: {
    candidates?: { content?: { parts?: { text?: string }[] } }[];
    promptFeedback?: { blockReason?: string };
  };
  try {
    data = JSON.parse(text);
  } catch {
    throw new HttpError(502, "Gemini 返回了无法解析的响应");
  }

  if (data.promptFeedback?.blockReason) {
    throw new HttpError(
      422,
      `图片或请求被 Gemini 安全策略拦截（${data.promptFeedback.blockReason}）`,
    );
  }

  const output = (data.candidates?.[0]?.content?.parts ?? [])
    .map((part) => part.text ?? "")
    .join("");
  if (!output.trim()) {
    throw new HttpError(502, "Gemini 没有返回任何内容，请重试");
  }
  return output;
}

async function callOpenAi(
  prompt: string,
  imageBase64: string,
  mimeType: string,
): Promise<string> {
  const apiKey = Deno.env.get("OPENAI_API_KEY")?.trim();
  if (!apiKey) {
    throw new HttpError(500, "服务端未配置 OPENAI_API_KEY，请联系管理员或切换识别引擎");
  }
  const model = (Deno.env.get("OPENAI_MODEL") ?? DEFAULT_OPENAI_MODEL).trim() ||
    DEFAULT_OPENAI_MODEL;

  const userContent: Record<string, unknown>[] = [
    { type: "text", text: prompt },
  ];
  if (imageBase64) {
    userContent.push({
      type: "image_url",
      image_url: { url: `data:${mimeType};base64,${imageBase64}` },
    });
  }

  const response = await fetch("https://api.openai.com/v1/chat/completions", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: `Bearer ${apiKey}`,
    },
    body: JSON.stringify({
      model,
      temperature: 0.2,
      max_tokens: 2048,
      response_format: { type: "json_object" },
      messages: [
        {
          role: "system",
          content: "你是一位严谨的营养师兼图像识别专家，只输出符合要求字段的 JSON。",
        },
        { role: "user", content: userContent },
      ],
    }),
  });

  const text = await response.text();
  if (!response.ok) {
    throw new HttpError(
      502,
      `OpenAI 请求失败（${response.status}）：${extractErrorMessage(text)}`,
    );
  }

  let data: {
    choices?: { message?: { content?: string } }[];
  };
  try {
    data = JSON.parse(text);
  } catch {
    throw new HttpError(502, "OpenAI 返回了无法解析的响应");
  }

  const content = data.choices?.[0]?.message?.content ?? "";
  if (!content.trim()) {
    throw new HttpError(502, "OpenAI 没有返回任何内容，请重试");
  }
  return content;
}

function jsonResponse(payload: unknown, status: number): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json; charset=utf-8" },
  });
}

Deno.serve(async (req: Request): Promise<Response> => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (req.method !== "POST") {
    return jsonResponse({ error: "只支持 POST 请求" }, 405);
  }

  try {
    let body: AnalyzeRequest;
    try {
      body = (await req.json()) as AnalyzeRequest;
    } catch {
      throw new HttpError(400, "请求体不是有效的 JSON");
    }

    const mode: "analyze" | "refine" =
      body.mode === "refine" ? "refine" : "analyze";
    const imageBase64 = (body.imageBase64 ?? "")
      .replace(/^data:image\/[a-zA-Z0-9.+-]+;base64,/, "")
      .trim();
    const mimeType = (body.mimeType ?? "image/jpeg").trim() || "image/jpeg";
    const mealTypeLabel = (body.mealTypeLabel ?? "一餐").trim() || "一餐";
    const note = (body.note ?? "").trim();
    const instruction = (body.instruction ?? "").trim();

    if (mode === "analyze" && !imageBase64) {
      throw new HttpError(400, "缺少图片数据 imageBase64");
    }
    if (mode === "refine" && !instruction) {
      throw new HttpError(400, "缺少补充说明 instruction");
    }
    if (imageBase64.length > MAX_BASE64_LENGTH) {
      throw new HttpError(413, "图片过大，请压缩到 1024px 以内后重试");
    }

    const prompt = mode === "refine"
      ? buildRefinePrompt(mealTypeLabel, body.previous ?? {}, instruction, note)
      : buildAnalyzePrompt(mealTypeLabel, note);

    const provider = (Deno.env.get("VISION_PROVIDER") ?? "gemini")
      .trim()
      .toLowerCase();
    const isOpenAi = provider === "openai";

    const rawText = isOpenAi
      ? await callOpenAi(prompt, imageBase64, mimeType)
      : await callGemini(prompt, imageBase64, mimeType);

    const parsed = parseJsonObject(rawText);
    const normalized = normalizeAnalysis(parsed, isOpenAi ? "openai" : "gemini");
    return jsonResponse(normalized, 200);
  } catch (error) {
    if (error instanceof HttpError) {
      return jsonResponse({ error: error.message }, error.status);
    }
    console.error("analyze-meal error", error);
    const message = error instanceof Error ? error.message : "未知错误";
    return jsonResponse({ error: `识别服务出错：${message}` }, 500);
  }
});

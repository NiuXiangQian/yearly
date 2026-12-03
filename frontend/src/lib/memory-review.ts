export type ReviewMedia = {
  id: number; title: string; media_type: string; timeline_day: string | null;
  taken_at_local: string | null; tags: string[]; remark: string;
  child_ids: number[];
  files: { id: number; file_role: string; mime_type: string }[];
  interview_status?: string;
};
export type ReviewCandidate = {
  child_id: number; name: string; similarity: number;
  reference_media_id: number; reference_thumbnail: string;
};
export type ReviewFace = {
  id: number; thumbnail: string; child_id: number | null; ignored: boolean;
  frame_seconds: number | null;
  review_group_id?: number;
  auto_assigned?: boolean; auto_match_score?: number | null;
  candidates: (ReviewCandidate & { reference_face_id: number })[];
  media: ReviewMedia;
};
export type ReviewQueue = {
  enabled: boolean; ready: boolean; message: string; items: ReviewFace[]; next_cursor: number | null;
  pending_faces: number; pending_memories: number; unanalysed_media: number;
  auto_link_enabled?: boolean;
};
export type InterviewState = {
  media: ReviewMedia; description: string; confirmed_people: string[];
  confirmed_pets?: string[];
  identity_questions: { face_id: number; question: string }[];
  faces: ReviewFace[]; face_enabled: boolean; face_ready: boolean;
  messages: { role: "user" | "assistant"; content: string }[];
  status: "not_started" | "draft" | "completed"; outdated: boolean;
  suggestions: null | {
    question: string; options: string[]; story: string;
    tags: { name: string; source: "visual" | "answer" | "existing"; evidence: string }[];
  };
};

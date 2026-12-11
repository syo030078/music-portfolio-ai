class Api::V1::ConversationsController < ApplicationController
  include ConversationRenderable

  before_action :set_conversation, only: [:show]

  # GET /api/v1/conversations
  def index
    # 現在のユーザーが参加している会話を取得（N+1防止）
    conversations = current_user.conversations
      .includes(:participants, :messages, :job, :contract)
      .order(updated_at: :desc)

    render json: {
      conversations: conversations.map do |conversation|
        conversation_base_json(conversation).merge(
          updated_at: conversation.updated_at,
          participants: conversation.participants.map { |p| participant_json(p) },
          last_message: conversation.messages.last&.then { |msg| last_message_json(msg) },
          unread_count: conversation.unread_count_for(current_user)
        )
      end
    }
  end

  # GET /api/v1/conversations/:uuid
  def show
    # 権限チェック
    unless @conversation.participant?(current_user)
      render_forbidden
      return
    end

    # メッセージ履歴取得（N+1防止）
    messages = @conversation.messages
      .includes(:sender)
      .order(created_at: :asc)

    render json: {
      conversation: conversation_base_json(@conversation).merge(
        participants: @conversation.participants.map { |p| participant_json(p, with_bio: true) },
        messages: messages.map { |msg| message_json(msg) }
      )
    }
  end

  # POST /api/v1/conversations
  # 参加者は親リソース（案件/契約）の当事者からサーバー側で決める
  def create
    result = ConversationCreationService.call(
      actor: current_user,
      job_uuid: conversation_params[:job_uuid],
      contract_uuid: conversation_params[:contract_uuid]
    )

    unless result.success?
      render_error(result.error, result.status)
      return
    end

    render json: { conversation: conversation_base_json(result.conversation) }, status: :created
  end

  private

  # 一覧の最新メッセージは送信者名を含まない（既存のレスポンスの形を維持する）
  def last_message_json(message)
    message_json(message).slice(:uuid, :content, :sender_uuid, :created_at)
  end

  def set_conversation
    @conversation = Conversation.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render_error('会話が見つかりません', :not_found)
  end

  def conversation_params
    params.require(:conversation).permit(:job_uuid, :contract_uuid)
  end
end

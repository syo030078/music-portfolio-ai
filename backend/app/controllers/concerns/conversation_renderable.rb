# 会話・メッセージ API の JSON 組み立て
#   ConversationsController と MessagesController で同じ形を返すために共有する
#   エンドポイントごとの差（参加者の bio 有無など）は呼び出し側で指定する
module ConversationRenderable
  extend ActiveSupport::Concern

  private

  def conversation_base_json(conversation)
    {
      uuid: conversation.id,
      job_uuid: conversation.job&.uuid,
      contract_uuid: conversation.contract&.uuid,
      created_at: conversation.created_at
    }
  end

  def participant_json(user, with_bio: false)
    json = { uuid: user.uuid, name: user.name }
    with_bio ? json.merge(bio: user.bio) : json
  end

  def message_json(message)
    {
      uuid: message.uuid,
      sender_uuid: message.sender.uuid,
      sender_name: message.sender.name,
      content: message.content,
      created_at: message.created_at
    }
  end
end
